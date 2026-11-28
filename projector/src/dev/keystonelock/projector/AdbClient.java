package dev.keystonelock.projector;

import android.util.Base64;

import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.DataInputStream;
import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.math.BigInteger;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.interfaces.RSAPublicKey;
import java.security.spec.PKCS8EncodedKeySpec;
import java.security.spec.X509EncodedKeySpec;

/**
 * A minimal ADB client: connect, authenticate with an RSA key, run one shell
 * command at a time and return its output.
 *
 * The projector's own adbd listens on port 5555 on every interface, loopback
 * included. Connecting to it from an app on the projector gives that app a
 * shell-user command line, which is allowed to inject key presses and read the
 * system log. Nothing else in Android lets an ordinary app do either.
 *
 * Protocol reference: packages/modules/adb/protocol.txt in AOSP.
 */
final class AdbClient implements Closeable {
    private static final int A_CNXN = 0x4e584e43;
    private static final int A_AUTH = 0x48545541;
    private static final int A_OPEN = 0x4e45504f;
    private static final int A_OKAY = 0x59414b4f;
    private static final int A_WRTE = 0x45545257;
    private static final int A_CLSE = 0x45534c43;

    private static final int VERSION = 0x01000000;
    private static final int MAX_PAYLOAD = 4096;

    private static final int AUTH_TOKEN = 1;
    private static final int AUTH_SIGNATURE = 2;
    private static final int AUTH_RSAPUBLICKEY = 3;

    /** ASN.1 header that marks the bytes after it as a SHA-1 digest. */
    private static final byte[] SHA1_DIGEST_INFO = {
        0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e, 0x03, 0x02, 0x1a, 0x05, 0x00, 0x04, 0x14
    };

    private static final int KEY_BITS = 2048;
    private static final int KEY_WORDS = KEY_BITS / 32;

    /** Called when the projector is showing its "Allow USB debugging?" prompt. */
    interface PromptListener {
        void onWaitingForApproval();
    }

    private final KeyPair keyPair;
    private Socket socket;
    private DataInputStream in;
    private OutputStream out;
    private int nextLocalId = 1;

    AdbClient(File keyDir) throws GeneralSecurityException, IOException {
        this.keyPair = loadOrCreateKey(keyDir);
    }

    private static final class Message {
        int command;
        int arg0;
        int arg1;
        byte[] data;
    }

    /**
     * Connects and authenticates. The first time, adbd does not know this app's
     * key, so the projector shows a prompt and this call waits for the answer.
     */
    synchronized void connect(String host, int port, PromptListener listener) throws IOException {
        close();
        socket = new Socket();
        socket.connect(new InetSocketAddress(host, port), 5000);
        socket.setTcpNoDelay(true);
        in = new DataInputStream(socket.getInputStream());
        out = socket.getOutputStream();

        send(A_CNXN, VERSION, MAX_PAYLOAD, "host::\0".getBytes(StandardCharsets.UTF_8));

        boolean signatureSent = false;
        socket.setSoTimeout(10_000);
        while (true) {
            Message m = read();
            if (m.command == A_CNXN) {
                socket.setSoTimeout(60_000);
                return;
            }
            if (m.command != A_AUTH || m.arg0 != AUTH_TOKEN) {
                throw new IOException("unexpected reply while connecting: 0x" + Integer.toHexString(m.command));
            }
            if (!signatureSent) {
                signatureSent = true;
                send(A_AUTH, AUTH_SIGNATURE, 0, sign(m.data));
            } else {
                // The signature was not recognized. Offer the public key, which
                // makes adbd ask the person in front of the projector.
                send(A_AUTH, AUTH_RSAPUBLICKEY, 0, publicKeyForAdb());
                if (listener != null) {
                    listener.onWaitingForApproval();
                }
                socket.setSoTimeout(120_000);
            }
        }
    }

    synchronized boolean isConnected() {
        return socket != null && socket.isConnected() && !socket.isClosed();
    }

    /** Runs a command as the shell user and returns everything it printed. */
    synchronized String shell(String command) throws IOException {
        if (!isConnected()) {
            throw new IOException("not connected");
        }
        int localId = nextLocalId++;
        send(A_OPEN, localId, 0, ("shell:" + command + "\0").getBytes(StandardCharsets.UTF_8));

        ByteArrayOutputStream output = new ByteArrayOutputStream();
        int remoteId = 0;
        while (true) {
            Message m = read();
            if (m.arg1 != localId) {
                // A late message for a stream that is already closed.
                continue;
            }
            if (m.command == A_OKAY) {
                remoteId = m.arg0;
            } else if (m.command == A_WRTE) {
                remoteId = m.arg0;
                output.write(m.data);
                send(A_OKAY, localId, remoteId, new byte[0]);
            } else if (m.command == A_CLSE) {
                send(A_CLSE, localId, m.arg0, new byte[0]);
                return new String(output.toByteArray(), StandardCharsets.UTF_8);
            } else {
                throw new IOException("unexpected message in shell stream: 0x" + Integer.toHexString(m.command));
            }
        }
    }

    @Override
    public synchronized void close() {
        if (socket != null) {
            try {
                socket.close();
            } catch (IOException ignored) {
                // Closing anyway.
            }
        }
        socket = null;
    }

    // ---- Wire format ----

    private void send(int command, int arg0, int arg1, byte[] data) throws IOException {
        int checksum = 0;
        for (byte b : data) {
            checksum += b & 0xff;
        }
        ByteBuffer header = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN);
        header.putInt(command).putInt(arg0).putInt(arg1)
              .putInt(data.length).putInt(checksum).putInt(~command);
        out.write(header.array());
        out.write(data);
        out.flush();
    }

    private Message read() throws IOException {
        byte[] raw = new byte[24];
        in.readFully(raw);
        ByteBuffer header = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN);
        Message m = new Message();
        m.command = header.getInt();
        m.arg0 = header.getInt();
        m.arg1 = header.getInt();
        int length = header.getInt();
        header.getInt(); // checksum, not verified on receive
        int magic = header.getInt();
        if (magic != ~m.command || length < 0 || length > 1024 * 1024) {
            throw new IOException("corrupt ADB message");
        }
        m.data = new byte[length];
        in.readFully(m.data);
        return m;
    }

    // ---- Keys ----

    private static KeyPair loadOrCreateKey(File dir) throws GeneralSecurityException, IOException {
        File privateFile = new File(dir, "adbkey.pk8");
        File publicFile = new File(dir, "adbkey.x509");
        KeyFactory factory = KeyFactory.getInstance("RSA");
        if (privateFile.exists() && publicFile.exists()) {
            PrivateKey priv = factory.generatePrivate(new PKCS8EncodedKeySpec(Files.readAllBytes(privateFile.toPath())));
            RSAPublicKey pub = (RSAPublicKey) factory.generatePublic(
                    new X509EncodedKeySpec(Files.readAllBytes(publicFile.toPath())));
            return new KeyPair(pub, priv);
        }
        KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
        generator.initialize(KEY_BITS);
        KeyPair pair = generator.generateKeyPair();
        Files.write(privateFile.toPath(), pair.getPrivate().getEncoded());
        Files.write(publicFile.toPath(), pair.getPublic().getEncoded());
        return pair;
    }

    /** adbd sends 20 random bytes and expects them signed as if they were a SHA-1 digest. */
    private byte[] sign(byte[] token) throws IOException {
        try {
            Signature signature = Signature.getInstance("NONEwithRSA");
            signature.initSign(keyPair.getPrivate());
            signature.update(SHA1_DIGEST_INFO);
            signature.update(token);
            return signature.sign();
        } catch (GeneralSecurityException e) {
            throw new IOException("could not sign the ADB token", e);
        }
    }

    /**
     * adbd wants the public key in its own layout (precomputed values for
     * Montgomery multiplication), base64 encoded, followed by a name.
     *
     *   uint32 words; uint32 n0inv; uint32 n[words]; uint32 rr[words]; uint32 exponent
     *
     * All little-endian, least significant word first.
     */
    private byte[] publicKeyForAdb() {
        RSAPublicKey pub = (RSAPublicKey) keyPair.getPublic();
        BigInteger n = pub.getModulus();
        BigInteger r32 = BigInteger.ONE.shiftLeft(32);
        BigInteger n0inv = n.mod(r32).modInverse(r32).negate().mod(r32);
        BigInteger rr = BigInteger.ONE.shiftLeft(KEY_BITS * 2).mod(n);

        ByteBuffer buffer = ByteBuffer.allocate(4 + 4 + KEY_WORDS * 4 * 2 + 4).order(ByteOrder.LITTLE_ENDIAN);
        buffer.putInt(KEY_WORDS);
        buffer.putInt(n0inv.intValue());
        putWords(buffer, n);
        putWords(buffer, rr);
        buffer.putInt(pub.getPublicExponent().intValue());

        String encoded = Base64.encodeToString(buffer.array(), Base64.NO_WRAP) + " keystone-lock@projector\0";
        return encoded.getBytes(StandardCharsets.UTF_8);
    }

    private static void putWords(ByteBuffer buffer, BigInteger value) {
        BigInteger mask = BigInteger.ONE.shiftLeft(32).subtract(BigInteger.ONE);
        for (int i = 0; i < KEY_WORDS; i++) {
            buffer.putInt(value.shiftRight(32 * i).and(mask).intValue());
        }
    }
}

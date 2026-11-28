package dev.keystonelock.projector;

import android.util.Log;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketException;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

/**
 * A very small HTTP/1.1 server: one request per connection, JSON in and out.
 * Every request must carry the session token, which is only readable from the
 * pattern on the wall.
 */
final class HttpServer {
    private static final String TAG = "KeystoneLock";
    private static final int MAX_BODY = 64 * 1024;

    static final class Response {
        final int status;
        final String body;

        Response(int status, String body) {
            this.status = status;
            this.body = body;
        }
    }

    interface Handler {
        Response handle(String method, String path, String body);
    }

    private final int port;
    private final String token;
    private final Handler handler;
    private ServerSocket server;

    HttpServer(int port, String token, Handler handler) {
        this.port = port;
        this.token = token;
        this.handler = handler;
    }

    synchronized void start() throws IOException {
        if (server != null) {
            return;
        }
        server = new ServerSocket(port);
        final ServerSocket listening = server;
        Thread accept = new Thread(new Runnable() {
            @Override
            public void run() {
                while (!listening.isClosed()) {
                    try {
                        final Socket socket = listening.accept();
                        new Thread(new Runnable() {
                            @Override
                            public void run() {
                                serve(socket);
                            }
                        }, "keystone-http-request").start();
                    } catch (SocketException closed) {
                        return;
                    } catch (IOException e) {
                        Log.w(TAG, "accept failed", e);
                    }
                }
            }
        }, "keystone-http-accept");
        accept.setDaemon(true);
        accept.start();
    }

    synchronized void stop() {
        if (server != null) {
            try {
                server.close();
            } catch (IOException ignored) {
                // Closing anyway.
            }
            server = null;
        }
    }

    private void serve(Socket socket) {
        try {
            socket.setSoTimeout(15_000);
            InputStream in = socket.getInputStream();
            String head = readHead(in);
            if (head == null) {
                return;
            }
            String[] lines = head.split("\r\n");
            String[] request = lines[0].split(" ");
            if (request.length < 2) {
                write(socket, new Response(400, error("bad request")));
                return;
            }
            String method = request[0];
            String path = request[1];
            int length = 0;
            String sent = null;
            for (int i = 1; i < lines.length; i++) {
                int colon = lines[i].indexOf(':');
                if (colon < 0) {
                    continue;
                }
                String name = lines[i].substring(0, colon).trim().toLowerCase(Locale.ROOT);
                String value = lines[i].substring(colon + 1).trim();
                if (name.equals("content-length")) {
                    length = Integer.parseInt(value);
                } else if (name.equals("x-keystone-token")) {
                    sent = value;
                }
            }
            if (!token.equals(sent)) {
                write(socket, new Response(401, error("missing or wrong token")));
                return;
            }
            if (length < 0 || length > MAX_BODY) {
                write(socket, new Response(413, error("body too large")));
                return;
            }
            byte[] body = new byte[length];
            int read = 0;
            while (read < length) {
                int n = in.read(body, read, length - read);
                if (n < 0) {
                    break;
                }
                read += n;
            }
            // Applying corners takes many seconds, so stop timing out the reply.
            socket.setSoTimeout(0);
            write(socket, handler.handle(method, path, new String(body, 0, read, StandardCharsets.UTF_8)));
        } catch (Exception e) {
            Log.w(TAG, "request failed", e);
            try {
                write(socket, new Response(500, error(String.valueOf(e.getMessage()))));
            } catch (IOException ignored) {
                // The phone has gone away.
            }
        } finally {
            try {
                socket.close();
            } catch (IOException ignored) {
                // Closing anyway.
            }
        }
    }

    /** Reads up to and including the blank line that ends the headers. */
    private static String readHead(InputStream in) throws IOException {
        ByteArrayOutputStream buffer = new ByteArrayOutputStream();
        int state = 0;
        while (buffer.size() < 8192) {
            int b = in.read();
            if (b < 0) {
                return null;
            }
            buffer.write(b);
            if (b == '\r' && (state == 0 || state == 2)) {
                state++;
            } else if (b == '\n' && (state == 1 || state == 3)) {
                state++;
                if (state == 4) {
                    return new String(buffer.toByteArray(), StandardCharsets.UTF_8);
                }
            } else {
                state = 0;
            }
        }
        return null;
    }

    private static void write(Socket socket, Response response) throws IOException {
        byte[] body = response.body.getBytes(StandardCharsets.UTF_8);
        String reason = response.status == 200 ? "OK" : "Error";
        String head = "HTTP/1.1 " + response.status + " " + reason + "\r\n"
                + "Content-Type: application/json; charset=utf-8\r\n"
                + "Content-Length: " + body.length + "\r\n"
                + "Connection: close\r\n\r\n";
        OutputStream out = socket.getOutputStream();
        out.write(head.getBytes(StandardCharsets.UTF_8));
        out.write(body);
        out.flush();
    }

    static String error(String message) {
        return "{\"error\":" + org.json.JSONObject.quote(message) + "}";
    }
}

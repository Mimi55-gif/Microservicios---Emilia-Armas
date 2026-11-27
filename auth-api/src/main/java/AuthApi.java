import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.Statement;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class AuthApi {

    static String dbUrl;

    static Connection conectar() throws Exception {
        return DriverManager.getConnection(dbUrl);
    }

    // Envía una respuesta JSON
    static void responder(HttpExchange ex, int codigo, String json) throws IOException {
        byte[] bytes = json.getBytes(StandardCharsets.UTF_8);
        ex.getResponseHeaders().set("Content-Type", "application/json");
        ex.sendResponseHeaders(codigo, bytes.length);
        try (OutputStream os = ex.getResponseBody()) {
            os.write(bytes);
        }
    }

    // Saca un campo de un JSON simple: {"usuario":"admin"}
    static String campo(String json, String nombre) {
        Matcher m = Pattern.compile("\"" + nombre + "\"\\s*:\\s*\"([^\"]*)\"").matcher(json);
        return m.find() ? m.group(1) : null;
    }

    public static void main(String[] args) throws Exception {
        Class.forName("org.sqlite.JDBC");
        String ruta = System.getenv().getOrDefault("DB_PATH", "/data/auth.db");
        Files.createDirectories(Path.of(ruta).getParent());
        dbUrl = "jdbc:sqlite:" + ruta;

        // Crear tablas y un usuario de prueba (admin / 1234)
        try (Connection c = conectar(); Statement st = c.createStatement()) {
            st.execute("CREATE TABLE IF NOT EXISTS credenciales (usuario TEXT PRIMARY KEY, password TEXT NOT NULL)");
            st.execute("CREATE TABLE IF NOT EXISTS registros (id INTEGER PRIMARY KEY AUTOINCREMENT, "
                    + "usuario TEXT, exitoso INTEGER, fecha TEXT DEFAULT CURRENT_TIMESTAMP)");
            st.execute("INSERT OR IGNORE INTO credenciales (usuario, password) VALUES ('admin', '1234')");
        }

        HttpServer server = HttpServer.create(new InetSocketAddress(8001), 0);

        // GET /health -> estado de la API
        server.createContext("/health", ex -> {
            responder(ex, 200, "{\"estado\":\"ok\",\"servicio\":\"auth-api\"}");
        });

        // POST /login -> valida credenciales
        server.createContext("/login", ex -> {
            if (!ex.getRequestMethod().equals("POST")) {
                responder(ex, 405, "{\"error\":\"Usa el método POST\"}");
                return;
            }
            String body = new String(ex.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
            String usuario = campo(body, "usuario");
            String password = campo(body, "password");
            if (usuario == null || password == null) {
                responder(ex, 400, "{\"error\":\"Faltan campos: usuario, password\"}");
                return;
            }
            try (Connection c = conectar()) {
                boolean valido;
                try (PreparedStatement ps = c.prepareStatement(
                        "SELECT 1 FROM credenciales WHERE usuario = ? AND password = ?")) {
                    ps.setString(1, usuario);
                    ps.setString(2, password);
                    valido = ps.executeQuery().next();
                }
                // Guardamos el intento en la tabla de registros
                try (PreparedStatement ps = c.prepareStatement(
                        "INSERT INTO registros (usuario, exitoso) VALUES (?, ?)")) {
                    ps.setString(1, usuario);
                    ps.setInt(2, valido ? 1 : 0);
                    ps.executeUpdate();
                }
                if (valido) {
                    responder(ex, 200, "{\"valido\":true,\"mensaje\":\"Credenciales válidas\"}");
                } else {
                    responder(ex, 401, "{\"valido\":false,\"mensaje\":\"Credenciales inválidas\"}");
                }
            } catch (Exception e) {
                responder(ex, 500, "{\"error\":\"" + e.getMessage() + "\"}");
            }
        });

        // GET /registros -> historial de intentos de login
        server.createContext("/registros", ex -> {
            try (Connection c = conectar(); Statement st = c.createStatement()) {
                ResultSet rs = st.executeQuery("SELECT id, usuario, exitoso, fecha FROM registros");
                StringBuilder sb = new StringBuilder("[");
                boolean primero = true;
                while (rs.next()) {
                    if (!primero) sb.append(",");
                    primero = false;
                    sb.append("{\"id\":").append(rs.getInt("id"))
                      .append(",\"usuario\":\"").append(rs.getString("usuario"))
                      .append("\",\"exitoso\":").append(rs.getInt("exitoso") == 1)
                      .append(",\"fecha\":\"").append(rs.getString("fecha")).append("\"}");
                }
                sb.append("]");
                responder(ex, 200, sb.toString());
            } catch (Exception e) {
                responder(ex, 500, "{\"error\":\"" + e.getMessage() + "\"}");
            }
        });

        server.start();
        System.out.println("Auth API en el puerto 8001");
    }
}

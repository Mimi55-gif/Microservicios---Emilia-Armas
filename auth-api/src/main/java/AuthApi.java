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
import java.util.HashMap;
import java.util.Map;
import java.util.ArrayList;
import java.util.List;

import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.dynamodb.model.AttributeValue;
import software.amazon.awssdk.services.dynamodb.model.ConditionalCheckFailedException;
import software.amazon.awssdk.services.dynamodb.model.PutItemRequest;
import software.amazon.awssdk.services.dynamodb.model.ScanRequest;
import software.amazon.awssdk.services.dynamodb.model.ScanResponse;
import software.amazon.awssdk.services.dynamodb.model.UpdateItemRequest;
import software.amazon.awssdk.services.dynamodb.model.ReturnValue;

public class AuthApi {

    static String dbUrl;
    static boolean dynamodbMode;
    static String dynamodbTable;
    static DynamoDbClient dynamodb;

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

    static Map<String, AttributeValue> dynamoKey(long id) {
        return Map.of("id", AttributeValue.builder().n(Long.toString(id)).build());
    }

    static long siguienteId() {
        Map<String, AttributeValue> attributes = dynamodb.updateItem(UpdateItemRequest.builder()
                .tableName(dynamodbTable)
                .key(dynamoKey(-1))
                .updateExpression("ADD next_id :increment")
                .expressionAttributeValues(Map.of(
                        ":increment", AttributeValue.builder().n("1").build()))
                .returnValues(ReturnValue.UPDATED_NEW)
                .build()).attributes();
        return Long.parseLong(attributes.get("next_id").n());
    }

    static List<Map<String, AttributeValue>> scanItems() {
        List<Map<String, AttributeValue>> items = new ArrayList<>();
        Map<String, AttributeValue> startKey = Map.of();
        do {
            ScanRequest.Builder request = ScanRequest.builder().tableName(dynamodbTable);
            if (!startKey.isEmpty()) request.exclusiveStartKey(startKey);
            ScanResponse page = dynamodb.scan(request.build());
            items.addAll(page.items());
            startKey = page.lastEvaluatedKey();
        } while (!startKey.isEmpty());
        return items;
    }

    static boolean esCredencialValida(String usuario, String password) {
        if (!dynamodbMode) {
            try (Connection c = conectar(); PreparedStatement ps = c.prepareStatement(
                    "SELECT 1 FROM credenciales WHERE usuario = ? AND password = ?")) {
                ps.setString(1, usuario);
                ps.setString(2, password);
                return ps.executeQuery().next();
            } catch (Exception e) {
                throw new RuntimeException(e);
            }
        }
        return scanItems().stream()
                .anyMatch(item -> item.containsKey("password")
                        && usuario.equals(item.getOrDefault("usuario", AttributeValue.builder().s("").build()).s())
                        && password.equals(item.get("password").s()));
    }

    static void registrarIntento(String usuario, boolean exitoso) {
        if (dynamodbMode) {
            Map<String, AttributeValue> item = new HashMap<>();
            item.put("id", AttributeValue.builder().n(Long.toString(siguienteId())).build());
            item.put("usuario", AttributeValue.builder().s(usuario).build());
            item.put("exitoso", AttributeValue.builder().bool(exitoso).build());
            item.put("fecha", AttributeValue.builder().s(java.time.Instant.now().toString()).build());
            dynamodb.putItem(PutItemRequest.builder().tableName(dynamodbTable).item(item).build());
            return;
        }
        try (Connection c = conectar(); PreparedStatement ps = c.prepareStatement(
                "INSERT INTO registros (usuario, exitoso) VALUES (?, ?)")) {
            ps.setString(1, usuario);
            ps.setInt(2, exitoso ? 1 : 0);
            ps.executeUpdate();
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
    }

    public static void main(String[] args) throws Exception {
        String dbMode = System.getenv().getOrDefault("DB_MODE", "sqlite");
        if (!dbMode.equals("sqlite") && !dbMode.equals("dynamodb")) {
            throw new IllegalArgumentException("DB_MODE debe ser sqlite o dynamodb");
        }
        dynamodbMode = dbMode.equals("dynamodb");
        if (dynamodbMode) {
            dynamodbTable = System.getenv("DYNAMODB_TABLE");
            if (dynamodbTable == null || dynamodbTable.isBlank()) {
                throw new IllegalArgumentException("DYNAMODB_TABLE es obligatorio con DB_MODE=dynamodb");
            }
            String region = System.getenv("AWS_REGION");
            if (region == null || region.isBlank()) {
                region = "us-east-1";
            }
            dynamodb = DynamoDbClient.builder().region(Region.of(region)).build();
            String usuario = System.getenv("AUTH_USERNAME");
            String password = System.getenv("AUTH_PASSWORD");
            if (usuario == null || password == null || usuario.isBlank() || password.isBlank()) {
                throw new IllegalArgumentException("AUTH_USERNAME y AUTH_PASSWORD son obligatorios en DynamoDB");
            }
            try {
                dynamodb.putItem(PutItemRequest.builder().tableName(dynamodbTable)
                        .item(Map.of(
                                "id", AttributeValue.builder().n("0").build(),
                                "usuario", AttributeValue.builder().s(usuario).build(),
                                "password", AttributeValue.builder().s(password).build()))
                        .conditionExpression("attribute_not_exists(id)").build());
            } catch (ConditionalCheckFailedException alreadySeeded) {
                // Preserve credentials already stored in the table.
            }
        } else {
            Class.forName("org.sqlite.JDBC");
            String ruta = System.getenv().getOrDefault("DB_PATH", "/data/auth.db");
            Files.createDirectories(Path.of(ruta).getParent());
            dbUrl = "jdbc:sqlite:" + ruta;
            try (Connection c = conectar(); Statement st = c.createStatement()) {
                st.execute("CREATE TABLE IF NOT EXISTS credenciales (usuario TEXT PRIMARY KEY, password TEXT NOT NULL)");
                st.execute("CREATE TABLE IF NOT EXISTS registros (id INTEGER PRIMARY KEY AUTOINCREMENT, "
                        + "usuario TEXT, exitoso INTEGER, fecha TEXT DEFAULT CURRENT_TIMESTAMP)");
                st.execute("INSERT OR IGNORE INTO credenciales (usuario, password) VALUES ('admin', '1234')");
            }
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
            try {
                boolean valido = esCredencialValida(usuario, password);
                registrarIntento(usuario, valido);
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
            try {
                StringBuilder sb = new StringBuilder("[");
                boolean primero = true;
                if (dynamodbMode) {
                    for (Map<String, AttributeValue> item : scanItems()) {
                        if (!item.containsKey("exitoso")) continue;
                        if (!primero) sb.append(",");
                        primero = false;
                        sb.append("{\"id\":").append(item.get("id").n())
                          .append(",\"usuario\":\"").append(item.get("usuario").s())
                          .append("\",\"exitoso\":").append(item.get("exitoso").bool())
                          .append(",\"fecha\":\"").append(item.get("fecha").s()).append("\"}");
                    }
                } else {
                    try (Connection c = conectar(); Statement st = c.createStatement();
                         ResultSet rs = st.executeQuery("SELECT id, usuario, exitoso, fecha FROM registros")) {
                        while (rs.next()) {
                            if (!primero) sb.append(",");
                            primero = false;
                            sb.append("{\"id\":").append(rs.getInt("id"))
                              .append(",\"usuario\":\"").append(rs.getString("usuario"))
                              .append("\",\"exitoso\":").append(rs.getInt("exitoso") == 1)
                              .append(",\"fecha\":\"").append(rs.getString("fecha")).append("\"}");
                        }
                    }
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

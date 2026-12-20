package com.example.aiservice.controller;

import com.example.aiservice.security.JwtService;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.servlet.mvc.method.annotation.StreamingResponseBody;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Map;

@RestController
@RequestMapping("/api/ai")
@Tag(name = "AI")
public class AiController {
    private final JwtService jwt;
    private final String ollamaUrl;
    private final HttpClient http = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(10))
            .build();

    public AiController(JwtService jwt, @Value("${app.ollama-url:http://host.docker.internal:11434}") String ollamaUrl) {
        this.jwt = jwt;
        this.ollamaUrl = ollamaUrl.replaceAll("/+$", "");
    }

    private String bearer(String auth) {
        if (auth == null || !auth.toLowerCase().startsWith("bearer ")) return null;
        return auth.substring(7).trim();
    }

    private ResponseEntity<Object> unauthorized() {
        return ResponseEntity.status(HttpStatus.UNAUTHORIZED).body(Map.of("error", "Not authenticated."));
    }

    private boolean isAuthenticated(String auth) {
        String token = bearer(auth);
        if (token == null || token.isEmpty()) return false;
        try {
            return jwt.verify(token) != null;
        } catch (Exception e) {
            return false;
        }
    }

    @GetMapping({"/models", "/tags"})
    @Operation(summary = "List AI models available in Ollama")
    public ResponseEntity<?> listModels(@RequestHeader(value = "Authorization", required = false) String auth) {
        if (!isAuthenticated(auth)) return unauthorized();
        try {
            HttpRequest req = HttpRequest.newBuilder()
                    .uri(URI.create(ollamaUrl + "/api/tags"))
                    .timeout(Duration.ofSeconds(30))
                    .GET()
                    .build();
            HttpResponse<String> resp = http.send(req, HttpResponse.BodyHandlers.ofString());
            if (resp.statusCode() != 200) {
                return ResponseEntity.status(resp.statusCode()).body(Map.of("error", "Ollama returned " + resp.statusCode(), "body", resp.body()));
            }
            return ResponseEntity.ok()
                    .contentType(MediaType.APPLICATION_JSON)
                    .body(resp.body());
        } catch (Exception e) {
            return ResponseEntity.status(HttpStatus.BAD_GATEWAY).body(Map.of("error", "Cannot reach Ollama: " + e.getMessage()));
        }
    }

    @PostMapping(value = "/generate")
    @Operation(summary = "Generate AI response via Ollama")
    public void generate(@RequestHeader(value = "Authorization", required = false) String auth,
                         @RequestBody Map<String, Object> body,
                         jakarta.servlet.http.HttpServletResponse response) throws IOException {
        if (!isAuthenticated(auth)) {
            response.setStatus(HttpStatus.UNAUTHORIZED.value());
            response.setContentType(MediaType.APPLICATION_JSON_VALUE);
            response.getWriter().write("{\"error\":\"Not authenticated.\"}");
            return;
        }
        boolean stream = body != null && Boolean.TRUE.equals(body.get("stream"));
        String jsonBody;
        try {
            jsonBody = new com.fasterxml.jackson.databind.ObjectMapper().writeValueAsString(body == null ? Map.of() : body);
        } catch (Exception e) {
            response.setStatus(HttpStatus.BAD_REQUEST.value());
            response.setContentType(MediaType.APPLICATION_JSON_VALUE);
            response.getWriter().write("{\"error\":\"Invalid request body\"}");
            return;
        }

        HttpRequest req = HttpRequest.newBuilder()
                .uri(URI.create(ollamaUrl + "/api/generate"))
                .timeout(Duration.ofMinutes(10))
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(jsonBody))
                .build();

        if (!stream) {
            try {
                HttpResponse<String> resp = http.send(req, HttpResponse.BodyHandlers.ofString());
                response.setStatus(resp.statusCode());
                response.setContentType(MediaType.APPLICATION_JSON_VALUE);
                response.getOutputStream().write(resp.body().getBytes(java.nio.charset.StandardCharsets.UTF_8));
            } catch (Exception e) {
                response.setStatus(HttpStatus.BAD_GATEWAY.value());
                response.setContentType(MediaType.APPLICATION_JSON_VALUE);
                response.getOutputStream().write(("{\"error\":\"Cannot reach Ollama: " + String.valueOf(e.getMessage()).replace("\"", "'") + "\"}").getBytes(java.nio.charset.StandardCharsets.UTF_8));
            }
            return;
        }

        try {
            HttpResponse<InputStream> resp = http.send(req, HttpResponse.BodyHandlers.ofInputStream());
            if (resp.statusCode() != 200) {
                String errBody;
                try (InputStream is = resp.body()) { errBody = new String(is.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8); }
                response.setStatus(resp.statusCode());
                response.setContentType(MediaType.APPLICATION_JSON_VALUE);
                response.getOutputStream().write(errBody.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                return;
            }
            response.setStatus(200);
            response.setContentType("application/x-ndjson");
            response.setCharacterEncoding("UTF-8");
            try (InputStream is = resp.body(); OutputStream os = response.getOutputStream()) {
                byte[] buf = new byte[8192];
                int n;
                while ((n = is.read(buf)) != -1) {
                    os.write(buf, 0, n);
                    os.flush();
                }
            } catch (IOException ignored) {
            }
        } catch (Exception e) {
            if (!response.isCommitted()) {
                response.setStatus(HttpStatus.BAD_GATEWAY.value());
                response.setContentType(MediaType.APPLICATION_JSON_VALUE);
                response.getOutputStream().write(("{\"error\":\"Cannot reach Ollama: " + String.valueOf(e.getMessage()).replace("\"", "'") + "\"}").getBytes(java.nio.charset.StandardCharsets.UTF_8));
            }
        }
    }
}

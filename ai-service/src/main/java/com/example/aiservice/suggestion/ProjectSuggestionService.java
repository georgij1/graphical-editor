package com.example.aiservice.suggestion;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * Asks the configured Ollama instance for short, actionable suggestions of
 * what to add or improve in an indexed project.
 */
@Service
public class ProjectSuggestionService {
    private static final int MAX_INDEX_CHARS = 12000;
    private static final Pattern PREFIX = Pattern.compile("^[-*\u2022\\d]+[.)]?\\s*");

    private final ObjectMapper mapper = new ObjectMapper();
    private final HttpClient http = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(10))
            .build();
    private final String ollamaUrl;

    public ProjectSuggestionService(
            @Value("${app.ollama-url:http://host.docker.internal:11434}") String ollamaUrl) {
        this.ollamaUrl = ollamaUrl.replaceAll("/+$", "");
    }

    public List<String> generate(String indexText, String model, String language, int count)
            throws Exception {
        final int wanted = Math.max(1, Math.min(count, 8));
        final String lang = language == null || language.isBlank() ? "English" : language;
        final String index = indexText == null ? "" : indexText;
        final String bounded = index.length() > MAX_INDEX_CHARS
                ? index.substring(0, MAX_INDEX_CHARS) + "\n..."
                : index;
        final String prompt = "You help inside a JavaFX project editor. Read the project "
                + "index and suggest what should be added or improved in this project next.\n"
                + "Reply in " + lang + ". Give exactly " + wanted
                + " short suggestions, one per line, without numbering, bullets or "
                + "explanations. Each suggestion must be an actionable request the user "
                + "can send to the assistant (max 70 characters).\n\n"
                + "Project index:\n" + bounded;
        final Map<String, Object> body = Map.of(
                "model", model,
                "prompt", prompt,
                "stream", false,
                "options", Map.of("temperature", 0.4));
        final HttpRequest request = HttpRequest.newBuilder()
                .uri(URI.create(ollamaUrl + "/api/generate"))
                .timeout(Duration.ofMinutes(10))
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(mapper.writeValueAsString(body)))
                .build();
        final HttpResponse<String> response =
                http.send(request, HttpResponse.BodyHandlers.ofString());
        if (response.statusCode() != 200) {
            throw new IllegalStateException(
                    "Ollama returned " + response.statusCode() + ": " + response.body());
        }
        final JsonNode node = mapper.readTree(response.body());
        return parse(node.path("response").asText(""), wanted);
    }

    /** Keeps the first [count] usable lines, stripping bullets and numbering. */
    public static List<String> parse(String raw, int count) {
        final List<String> out = new ArrayList<>();
        if (raw == null) return out;
        for (String line : raw.split("\n")) {
            String value = line.strip();
            if (value.isEmpty()) continue;
            value = PREFIX.matcher(value).replaceFirst("").strip();
            if (value.length() < 3) continue;
            if (value.length() > 90) value = value.substring(0, 90) + "...";
            if (out.contains(value)) continue;
            out.add(value);
            if (out.size() >= count) break;
        }
        return out;
    }
}

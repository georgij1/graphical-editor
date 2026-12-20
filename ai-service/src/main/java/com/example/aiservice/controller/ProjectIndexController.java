package com.example.aiservice.controller;

import com.example.aiservice.index.ProjectIndexService;
import com.example.aiservice.security.JwtService;
import com.example.aiservice.suggestion.ProjectSuggestionService;
import io.jsonwebtoken.Claims;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

@RestController
@RequestMapping("/api/ai/index")
@Tag(name = "AI project index")
public class ProjectIndexController {
    private final JwtService jwt;
    private final ProjectIndexService indexService;
    private final ProjectSuggestionService suggestionService;

    public ProjectIndexController(
            JwtService jwt,
            ProjectIndexService indexService,
            ProjectSuggestionService suggestionService) {
        this.jwt = jwt;
        this.indexService = indexService;
        this.suggestionService = suggestionService;
    }

    private Claims claims(String auth) {
        if (auth == null || !auth.toLowerCase().startsWith("bearer ")) return null;
        final String token = auth.substring(7).trim();
        if (token.isEmpty()) return null;
        try {
            return jwt.verify(token);
        } catch (Exception e) {
            return null;
        }
    }

    private String userKey(Claims claims) {
        final String id = jwt.userId(claims);
        if (id != null && !id.isBlank()) return id;
        final String email = jwt.email(claims);
        return email == null ? "anonymous" : email;
    }

    private String key(Claims claims, String projectId) {
        return userKey(claims) + ":" + projectId;
    }

    private ResponseEntity<Object> unauthorized() {
        return ResponseEntity.status(HttpStatus.UNAUTHORIZED)
                .body(Map.of("error", "Not authenticated."));
    }

    @PostMapping
    @Operation(summary = "Build (or rebuild) the index of a project for the AI chat")
    public ResponseEntity<Object> build(
            @RequestHeader(value = "Authorization", required = false) String auth,
            @RequestBody(required = false) Map<String, Object> body) {
        final Claims claims = claims(auth);
        if (claims == null) return unauthorized();
        final Map<String, Object> payload = body == null ? Map.of() : body;
        final String projectId = String.valueOf(payload.getOrDefault("projectId", "")).trim();
        if (projectId.isEmpty()) {
            return ResponseEntity.badRequest().body(Map.of("error", "projectId is required."));
        }
        final List<ProjectIndexService.FileEntry> files = new ArrayList<>();
        if (payload.get("files") instanceof List<?> list) {
            for (Object item : list) {
                if (!(item instanceof Map<?, ?> map)) continue;
                final String path = map.get("path") == null ? "" : String.valueOf(map.get("path"));
                final String content = map.get("content") == null ? "" : String.valueOf(map.get("content"));
                files.add(new ProjectIndexService.FileEntry(path, content));
            }
        }
        final ProjectIndexService.ProjectMeta meta = new ProjectIndexService.ProjectMeta(
                value(payload, "name"),
                value(payload, "package"),
                value(payload, "mainClass"),
                value(payload, "buildTool"),
                value(payload, "description"));
        return ResponseEntity.ok(indexService.index(key(claims, projectId), projectId, meta, files));
    }

    private static String value(Map<String, Object> body, String key) {
        final Object value = body.get(key);
        return value == null ? "" : String.valueOf(value).trim();
    }

    @GetMapping("/{projectId}")
    @Operation(summary = "Describe the stored index of a project")
    public ResponseEntity<Object> get(
            @RequestHeader(value = "Authorization", required = false) String auth,
            @PathVariable String projectId) {
        final Claims claims = claims(auth);
        if (claims == null) return unauthorized();
        final ProjectIndexService.IndexResult result = indexService.get(key(claims, projectId));
        if (result == null) {
            return ResponseEntity.status(HttpStatus.NOT_FOUND)
                    .body(Map.of("error", "Project is not indexed."));
        }
        return ResponseEntity.ok(result);
    }

    @PostMapping("/{projectId}/search")
    @Operation(summary = "Search the indexed project for the fragments relevant to a prompt")
    public ResponseEntity<Object> search(
            @RequestHeader(value = "Authorization", required = false) String auth,
            @PathVariable String projectId,
            @RequestBody(required = false) Map<String, Object> body) {
        final Claims claims = claims(auth);
        if (claims == null) return unauthorized();
        final Map<String, Object> payload = body == null ? Map.of() : body;
        final String query = payload.get("query") == null ? "" : String.valueOf(payload.get("query"));
        int limit = 8;
        if (payload.get("limit") instanceof Number number) {
            limit = number.intValue();
        }
        final String key = key(claims, projectId);
        if (indexService.get(key) == null) {
            return ResponseEntity.status(HttpStatus.NOT_FOUND)
                    .body(Map.of("error", "Project is not indexed."));
        }
        return ResponseEntity.ok(Map.of(
                "query", query,
                "results", indexService.search(key, query, limit)));
    }

    @DeleteMapping("/{projectId}")
    @Operation(summary = "Forget the stored index of a project")
    public ResponseEntity<Object> delete(
            @RequestHeader(value = "Authorization", required = false) String auth,
            @PathVariable String projectId) {
        final Claims claims = claims(auth);
        if (claims == null) return unauthorized();
        return ResponseEntity.ok(Map.of("deleted", indexService.remove(key(claims, projectId))));
    }

    @PostMapping("/{projectId}/suggestions")
    @Operation(summary = "Suggest what to add or improve in an indexed project")
    public ResponseEntity<Object> suggestions(
            @RequestHeader(value = "Authorization", required = false) String auth,
            @PathVariable String projectId,
            @RequestBody(required = false) Map<String, Object> body) {
        final Claims claims = claims(auth);
        if (claims == null) return unauthorized();
        final ProjectIndexService.IndexResult index = indexService.get(key(claims, projectId));
        if (index == null) {
            return ResponseEntity.status(HttpStatus.NOT_FOUND)
                    .body(Map.of("error", "Project is not indexed."));
        }
        final Map<String, Object> payload = body == null ? Map.of() : body;
        final String model = value(payload, "model");
        if (model.isEmpty()) {
            return ResponseEntity.badRequest().body(Map.of("error", "model is required."));
        }
        final String language = value(payload, "language").isEmpty()
                ? "English"
                : value(payload, "language");
        int count = 4;
        if (payload.get("count") instanceof Number number) {
            count = number.intValue();
        }
        try {
            final List<String> suggestions =
                    suggestionService.generate(index.text(), model, language, count);
            return ResponseEntity.ok(Map.of(
                    "projectId", projectId,
                    "model", model,
                    "language", language,
                    "suggestions", suggestions));
        } catch (Exception e) {
            return ResponseEntity.status(HttpStatus.BAD_GATEWAY)
                    .body(Map.of("error", "Cannot generate suggestions: "
                            + String.valueOf(e.getMessage())));
        }
    }
}

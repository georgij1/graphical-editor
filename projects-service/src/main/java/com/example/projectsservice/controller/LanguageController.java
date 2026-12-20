package com.example.projectsservice.controller;

import com.example.projectsservice.security.JwtService;
import com.example.projectsservice.service.LanguageStore;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

@RestController
@RequestMapping("/api")
@Tag(name = "Languages")
public class LanguageController {
    private final LanguageStore store;
    private final JwtService jwt;

    public LanguageController(LanguageStore store, JwtService jwt) {
        this.store = store;
        this.jwt = jwt;
    }

    private String bearer(String auth) {
        if (auth == null || !auth.toLowerCase().startsWith("bearer ")) return null;
        return auth.substring(7).trim();
    }

    private io.jsonwebtoken.Claims auth(String authHeader) {
        String t = bearer(authHeader);
        if (t == null) return null;
        return jwt.verify(t);
    }

    @GetMapping("/languages")
    @Operation(summary = "List available custom languages")
    public ResponseEntity<?> list(@RequestHeader(value = "Authorization", required = false) String auth) {
        var claims = auth(auth);
        String uid = claims == null ? null : jwt.userId(claims);
        return ResponseEntity.ok(Map.of("languages", store.listVisible(uid)));
    }

    @PutMapping("/languages/{id}")
    @Operation(summary = "Create or update a custom language")
    public ResponseEntity<?> save(@RequestHeader("Authorization") String auth,
                                  @PathVariable String id,
                                  @RequestBody Map<String, Object> body) {
        var claims = auth(auth);
        if (claims == null) return ResponseEntity.status(401).body(Map.of("error", "Not authenticated."));
        body.put("id", id);
        try {
            return ResponseEntity.ok(store.save(body, jwt.userId(claims), jwt.email(claims)));
        } catch (SecurityException e) {
            return ResponseEntity.status(403).body(Map.of("error", "You cannot change this language."));
        }
    }

    @DeleteMapping("/languages/{id}")
    @Operation(summary = "Delete a custom language")
    public ResponseEntity<?> delete(@RequestHeader("Authorization") String auth, @PathVariable String id) {
        var claims = auth(auth);
        if (claims == null) return ResponseEntity.status(401).body(Map.of("error", "Not authenticated."));
        try {
            boolean ok = store.delete(id, jwt.userId(claims));
            if (!ok) return ResponseEntity.status(404).body(Map.of("error", "Language not found."));
            return ResponseEntity.ok(Map.of("ok", true));
        } catch (SecurityException e) {
            return ResponseEntity.status(403).body(Map.of("error", "You cannot delete this language."));
        }
    }
}

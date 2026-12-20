package com.example.projectsservice.service;

import com.example.projectsservice.model.LanguageRecord;
import com.example.projectsservice.repository.LanguageRepository;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.Instant;
import java.util.*;

@Service
public class LanguageStore {
    private final LanguageRepository repo;
    private final ObjectMapper mapper = new ObjectMapper();

    public LanguageStore(LanguageRepository repo) {
        this.repo = repo;
    }

    @Transactional(readOnly = true)
    public List<Map<String, Object>> listVisible(String userId) {
        List<Map<String, Object>> result = new ArrayList<>();
        List<LanguageRecord> records = (userId == null || userId.isBlank())
                ? repo.findAll().stream().filter(r -> r.isPublic).toList()
                : repo.findByOwnerIdOrIsPublicTrue(userId);
        for (LanguageRecord r : records) {
            Map<String, Object> item = parse(r.data);
            if (item == null) continue;
            item.put("id", r.languageId);
            item.put("ownerId", r.ownerId);
            item.put("ownerEmail", r.ownerEmail);
            item.put("name", r.name);
            item.put("isPublic", r.isPublic);
            item.put("updatedAt", r.updatedAt == null ? null : r.updatedAt.toString());
            result.add(item);
        }
        result.sort((a, b) -> String.valueOf(a.getOrDefault("name", "")).compareToIgnoreCase(String.valueOf(b.getOrDefault("name", ""))));
        return result;
    }

    @Transactional(readOnly = true)
    public Map<String, Object> find(String id) {
        return repo.findById(id).map(r -> {
            Map<String, Object> item = parse(r.data);
            if (item == null) item = new LinkedHashMap<>();
            item.put("id", r.languageId);
            item.put("ownerId", r.ownerId);
            item.put("ownerEmail", r.ownerEmail);
            item.put("name", r.name);
            item.put("isPublic", r.isPublic);
            item.put("updatedAt", r.updatedAt == null ? null : r.updatedAt.toString());
            return item;
        }).orElse(null);
    }

    @Transactional
    public Map<String, Object> save(Map<String, Object> body, String userId, String email) {
        String id = String.valueOf(body.getOrDefault("id", "")).trim();
        if (id.isEmpty()) id = UUID.randomUUID().toString();
        LanguageRecord rec = repo.findById(id).orElse(new LanguageRecord());
        if (rec.languageId != null && rec.ownerId != null && !rec.ownerId.equals(userId)) {
            throw new SecurityException("Forbidden");
        }
        rec.languageId = id;
        if (rec.ownerId == null || rec.ownerId.isBlank()) rec.ownerId = userId;
        if (rec.ownerEmail == null || rec.ownerEmail.isBlank()) rec.ownerEmail = email;
        rec.name = String.valueOf(body.getOrDefault("name", "Custom language")).trim();
        if (rec.name.isEmpty()) rec.name = "Custom language";
        rec.isPublic = Boolean.TRUE.equals(body.get("isPublic"));
        rec.updatedAt = Instant.now();
        try {
            Map<String, Object> data = new LinkedHashMap<>(body);
            data.put("id", id);
            data.put("ownerId", rec.ownerId);
            data.put("ownerEmail", rec.ownerEmail);
            data.put("name", rec.name);
            data.put("isPublic", rec.isPublic);
            data.put("updatedAt", rec.updatedAt.toString());
            rec.data = mapper.writeValueAsString(data);
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
        repo.save(rec);
        return parse(rec.data);
    }

    @Transactional
    public boolean delete(String id, String userId) {
        LanguageRecord rec = repo.findById(id).orElse(null);
        if (rec == null) return false;
        if (rec.ownerId != null && !rec.ownerId.equals(userId)) {
            throw new SecurityException("Forbidden");
        }
        repo.deleteById(id);
        return true;
    }

    @SuppressWarnings("unchecked")
    private Map<String, Object> parse(String json) {
        try {
            return mapper.readValue(json, Map.class);
        } catch (Exception e) {
            return null;
        }
    }
}

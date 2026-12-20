package com.example.projectsservice.controller;

import com.example.projectsservice.model.ProjectMember;
import com.example.projectsservice.model.SharedProject;
import com.example.projectsservice.security.JwtService;
import com.example.projectsservice.service.ProjectFileStorageService;
import com.example.projectsservice.service.ProjectStore;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.*;

@RestController
@RequestMapping("/api")
@Tag(name = "Projects")
public class ProjectController {
    private final ProjectStore projects;
    private final JwtService jwt;
    private final ProjectFileStorageService projectFiles;

    public ProjectController(ProjectStore projects, JwtService jwt, ProjectFileStorageService projectFiles) {
        this.projects = projects;
        this.jwt = jwt;
        this.projectFiles = projectFiles;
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

    @GetMapping("/projects")
    @Operation(summary = "List shared projects readable by the user")
    public ResponseEntity<?> listProjects(@RequestHeader("Authorization") String auth) {
        var claims = auth(auth);
        if (claims == null) return ResponseEntity.status(401).body(Map.of("error", "Not authenticated."));
        String uid = jwt.userId(claims);
        String email = jwt.email(claims);
        var list = projects.listFor(uid, email);
        return ResponseEntity.ok(Map.of("projects", list));
    }

    @GetMapping("/projects/{id}")
    @Operation(summary = "Get one shared project")
    public ResponseEntity<?> getProject(@RequestHeader("Authorization") String auth, @PathVariable String id) {
        var claims = auth(auth);
        if (claims == null) return ResponseEntity.status(401).body(Map.of("error", "Not authenticated."));
        SharedProject p = projects.find(id);
        if (p == null) return ResponseEntity.status(404).body(Map.of("error", "Project not found."));
        String uid = jwt.userId(claims);
        String email = jwt.email(claims);
        if (!p.canRead(uid, email)) return ResponseEntity.status(403).body(Map.of("error", "You cannot open this project."));
        return ResponseEntity.ok(p);
    }

    @PutMapping("/projects/{id}")
    @Operation(summary = "Create or update a shared project")
    public ResponseEntity<?> saveProject(@RequestHeader("Authorization") String auth, @PathVariable String id, @RequestBody Map<String, Object> body) {
        var claims = auth(auth);
        if (claims == null) return ResponseEntity.status(401).body(Map.of("error", "Not authenticated."));
        String uid = jwt.userId(claims);
        String email = jwt.email(claims);
        SharedProject existing = projects.find(id);
        if (existing != null && !existing.canEdit(uid, email)) {
            return ResponseEntity.status(403).body(Map.of("error", "You cannot change this project."));
        }
        SharedProject project = fromJson(body, id, existing, uid, email);
        String ownerId = project.ownerId == null ? uid : project.ownerId;
        String newName = project.name == null ? "" : project.name.trim();
        if (!newName.isEmpty()) {
            for (SharedProject p : projects.listAll()) {
                if (p == null || p.id == null || p.id.equals(id)) continue;
                if (ownerId != null && ownerId.equals(p.ownerId)
                        && p.name != null && p.name.trim().equalsIgnoreCase(newName)) {
                    return ResponseEntity.status(409).body(Map.of("error", "A project with this name already exists."));
                }
            }
        }
        SharedProject saved = projects.save(project);
        return ResponseEntity.ok(saved);
    }

    @DeleteMapping("/projects/{id}")
    @Operation(summary = "Delete a shared project")
    public ResponseEntity<?> deleteProject(@RequestHeader("Authorization") String auth, @PathVariable String id) {
        var claims = auth(auth);
        if (claims == null) return ResponseEntity.status(401).body(Map.of("error", "Not authenticated."));
        String uid = jwt.userId(claims);
        SharedProject project = projects.find(id);
        if (project == null) return ResponseEntity.status(404).body(Map.of("error", "Project not found."));
        if (!project.ownerId.equals(uid)) return ResponseEntity.status(403).body(Map.of("error", "Only the owner can delete the project."));
        projects.delete(id);
        return ResponseEntity.noContent().build();
    }

    private SharedProject fromJson(Map<String, Object> body, String id, SharedProject existing, String uid, String email) {
        SharedProject p = new SharedProject();
        p.id = id;
        p.name = str(body, "name");
        if (p.name.isEmpty()) p.name = existing == null ? "Untitled" : existing.name;
        p.packageName = str(body, "package");
        if (p.packageName.isEmpty() && existing != null) p.packageName = existing.packageName;
        p.mainClass = str(body, "mainClass");
        if (p.mainClass.isEmpty()) p.mainClass = existing == null ? "MainApp" : existing.mainClass;
        p.description = str(body, "description");
        p.buildTool = str(body, "buildTool");
        if (p.buildTool.isEmpty()) p.buildTool = existing == null ? "maven" : (existing.buildTool == null || existing.buildTool.isEmpty() ? "maven" : existing.buildTool);
        if (!"gradle".equals(p.buildTool) && !"maven".equals(p.buildTool)) p.buildTool = "maven";
        p.ownerId = existing == null ? uid : existing.ownerId;
        p.ownerEmail = existing == null ? email : existing.ownerEmail;
        p.revision = existing == null ? 0 : existing.revision;
        Object members = body.get("members");
        if (members instanceof List) {
            p.members.clear();
            for (Object m : (List<?>) members) {
                if (m instanceof Map) {
                    Map<?, ?> mm = (Map<?, ?>) m;
                    p.members.add(new ProjectMember(strMap(mm, "email"), strMap(mm, "role").isEmpty() ? "editor" : strMap(mm, "role")));
                }
            }
        } else if (existing != null) {
            p.members = existing.members;
        }
        Object scenes = body.get("scenes");
        if (scenes instanceof List) {
            p.scenes = new ArrayList<>();
            for (Object s : (List<?>) scenes) {
                if (s instanceof Map) p.scenes.add(new java.util.HashMap<>((Map<String, Object>) s));
            }
        } else if (existing != null) {
            p.scenes = existing.scenes;
        }
        Object sources = body.get("sources");
        if (sources instanceof Map) {
            p.sources = new java.util.HashMap<>();
            for (var e : ((Map<?, ?>) sources).entrySet()) {
                p.sources.put(String.valueOf(e.getKey()), String.valueOf(e.getValue()));
            }
        } else if (existing != null) {
            p.sources = existing.sources;
        }
        Object aiModel = body.get("aiModel");
        if (aiModel != null && !String.valueOf(aiModel).trim().isEmpty()) {
            p.aiModel = String.valueOf(aiModel).trim();
        } else if (existing != null) {
            p.aiModel = existing.aiModel;
        }
        Object aiAccessMode = body.get("aiAccessMode");
        if (aiAccessMode != null && !String.valueOf(aiAccessMode).trim().isEmpty()) {
            p.aiAccessMode = String.valueOf(aiAccessMode).trim();
        } else if (existing != null) {
            p.aiAccessMode = existing.aiAccessMode;
        }
        Object aiProjectIndex = body.get("aiProjectIndex");
        if (aiProjectIndex != null && !String.valueOf(aiProjectIndex).isEmpty()) {
            p.aiProjectIndex = String.valueOf(aiProjectIndex);
        } else if (existing != null) {
            p.aiProjectIndex = existing.aiProjectIndex;
        }
        Object aiProjectIndexAt = body.get("aiProjectIndexAt");
        if (aiProjectIndexAt != null && !String.valueOf(aiProjectIndexAt).trim().isEmpty()) {
            p.aiProjectIndexAt = String.valueOf(aiProjectIndexAt).trim();
        } else if (existing != null) {
            p.aiProjectIndexAt = existing.aiProjectIndexAt;
        }
        if (body.containsKey("emptyStateIcon")) {
            String value = str(body, "emptyStateIcon").trim();
            p.emptyStateIcon = value.isEmpty() ? null : value;
        } else if (existing != null) {
            p.emptyStateIcon = existing.emptyStateIcon;
        }
        if (body.containsKey("emptyStateTitle")) {
            String value = str(body, "emptyStateTitle").trim();
            p.emptyStateTitle = value.isEmpty() ? null : value;
        } else if (existing != null) {
            p.emptyStateTitle = existing.emptyStateTitle;
        }
        if (body.containsKey("emptyStateBackground")) {
            String value = str(body, "emptyStateBackground").trim();
            p.emptyStateBackground = value.isEmpty() ? null : value;
        } else if (existing != null) {
            p.emptyStateBackground = existing.emptyStateBackground;
        }
        if (body.containsKey("emptyStateForeground")) {
            String value = str(body, "emptyStateForeground").trim();
            p.emptyStateForeground = value.isEmpty() ? null : value;
        } else if (existing != null) {
            p.emptyStateForeground = existing.emptyStateForeground;
        }
        if (body.containsKey("emptyStateAiChatOpen")) {
            Object value = body.get("emptyStateAiChatOpen");
            p.emptyStateAiChatOpen = value instanceof Boolean
                ? (Boolean) value
                : Boolean.parseBoolean(String.valueOf(value));
        } else if (existing != null) {
            p.emptyStateAiChatOpen = existing.emptyStateAiChatOpen;
        }
        if (body.containsKey("emptyStateCustomIcons")) {
            p.emptyStateCustomIcons = new ArrayList<>();
            Object rawIcons = body.get("emptyStateCustomIcons");
            if (rawIcons instanceof List) {
                for (Object item : (List<?>) rawIcons) {
                    if (item == null) continue;
                    String value = String.valueOf(item).trim();
                    if (!value.isEmpty() && !p.emptyStateCustomIcons.contains(value)) {
                        p.emptyStateCustomIcons.add(value);
                    }
                }
            }
        } else if (existing != null && existing.emptyStateCustomIcons != null) {
            p.emptyStateCustomIcons = existing.emptyStateCustomIcons;
        }
        if (body.containsKey("appliedAiCodeBlocks")) {
            p.appliedAiCodeBlocks = new ArrayList<>();
            Object rawCodes = body.get("appliedAiCodeBlocks");
            if (rawCodes instanceof List) {
                for (Object item : (List<?>) rawCodes) {
                    if (item == null) continue;
                    String value = String.valueOf(item).trim();
                    if (!value.isEmpty() && !p.appliedAiCodeBlocks.contains(value)) {
                        p.appliedAiCodeBlocks.add(value);
                    }
                }
            }
        } else if (existing != null && existing.appliedAiCodeBlocks != null) {
            p.appliedAiCodeBlocks = existing.appliedAiCodeBlocks;
        }
        Object aiCustomModels = body.get("aiCustomModels");
        if (aiCustomModels instanceof List) {
            p.aiCustomModels = new ArrayList<>();
            for (Object m : (List<?>) aiCustomModels) {
                if (m instanceof Map) {
                    p.aiCustomModels.add(new java.util.HashMap<>((Map<String, Object>) m));
                }
            }
        } else if (existing != null && existing.aiCustomModels != null) {
            p.aiCustomModels = existing.aiCustomModels;
        }
        Object aiHiddenModels = body.get("aiHiddenModels");
        if (aiHiddenModels instanceof List) {
            p.aiHiddenModels = new ArrayList<>();
            for (Object m : (List<?>) aiHiddenModels) {
                if (m != null && !String.valueOf(m).trim().isEmpty()) {
                    p.aiHiddenModels.add(String.valueOf(m).trim());
                }
            }
        } else if (existing != null && existing.aiHiddenModels != null) {
            p.aiHiddenModels = existing.aiHiddenModels;
        }
        Object aiHiddenDefaultsSeeded = body.get("aiHiddenDefaultsSeeded");
        if (aiHiddenDefaultsSeeded instanceof Boolean) {
            p.aiHiddenDefaultsSeeded = (Boolean) aiHiddenDefaultsSeeded;
        } else if (existing != null) {
            p.aiHiddenDefaultsSeeded = existing.aiHiddenDefaultsSeeded;
        }
        if (body.get("inviteToken") != null) p.inviteToken = body.get("inviteToken").toString();
        if (body.get("inviteRole") != null) p.inviteRole = body.get("inviteRole").toString();
        return p;
    }

    private String str(Map<String, Object> body, String key) {
        Object v = body.get(key);
        return v == null ? "" : v.toString();
    }

    private String strMap(Map<?, ?> m, String key) {
        Object v = m.get(key);
        return v == null ? "" : v.toString();
    }
}

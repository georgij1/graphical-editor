package com.example.aiservice.index;

import org.springframework.stereotype.Service;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Builds a searchable index of a project's source files for the AI chat.
 *
 * <p>The index is kept in memory per user and project. It is rebuilt from the
 * project files sent by the client, so the service stays stateless on disk:
 * after a restart the client simply indexes the project again.</p>
 */
@Service
public class ProjectIndexService {
    public record FileEntry(String path, String content) {
    }

    public record ProjectMeta(String name, String packageName, String mainClass,
                              String buildTool, String description) {
    }

    public record Chunk(String id, String path, String kind, String title,
                        int startLine, int endLine, String text) {
    }

    /** Full index kept in memory (the chunk list is not sent to the client). */
    public record ProjectIndex(String projectId, String name, String generatedAt,
                               int files, int chunks, int chars, String text,
                               List<Chunk> chunkList) {
    }

    /** Light-weight index description returned by the API. */
    public record IndexResult(String projectId, String name, String generatedAt,
                              int files, int chunks, int chars, String text) {
    }

    public record SearchHit(String id, String path, String kind, String title,
                            int startLine, int endLine, double score, String text) {
    }

    public static final int MAX_TEXT_CHARS = 60000;
    private static final int MAX_FILE_CHARS = 6000;
    private static final int CHUNK_MAX_CHARS = 3500;
    private static final int SEARCH_EXCERPT_CHARS = 1200;

    private static final Pattern WORD = Pattern.compile("[\\p{L}\\p{N}_]+");
    private static final Set<String> STOP_WORDS = Set.of(
            "the", "and", "for", "with", "this", "that", "from", "into", "what",
            "how", "why", "where", "when", "which", "there", "here", "have",
            "has", "are", "was", "were", "not", "but", "you", "your",
            "где", "как", "что", "для", "или", "это", "при", "без", "под", "над",
            "его", "она", "они", "все", "всё", "есть", "нужно", "можно");

    private final Map<String, ProjectIndex> indexes = new ConcurrentHashMap<>();

    public IndexResult index(String key, String projectId, ProjectMeta meta,
                             List<FileEntry> entries) {
        final ProjectMeta projectMeta = meta == null
                ? new ProjectMeta("", "", "", "", "")
                : meta;
        final List<FileEntry> files = new ArrayList<>();
        for (final FileEntry entry : entries == null ? List.<FileEntry>of() : entries) {
            if (entry == null || entry.path() == null || entry.path().isBlank()) {
                continue;
            }
            final String content = entry.content() == null ? "" : entry.content();
            if (content.isBlank()) {
                continue;
            }
            files.add(new FileEntry(normalizePath(entry.path()), content));
        }
        files.sort(Comparator
                .comparingInt((FileEntry f) -> -priority(f.path()))
                .thenComparing(FileEntry::path));

        final List<Chunk> chunks = new ArrayList<>();
        for (final FileEntry file : files) {
            chunks.addAll(chunkFile(file));
        }

        final StringBuilder text = new StringBuilder();
        text.append("Project index\n");
        text.append("Name: ").append(projectMeta.name()).append('\n');
        if (!projectMeta.packageName().isBlank()) {
            text.append("Package: ").append(projectMeta.packageName()).append('\n');
        }
        if (!projectMeta.mainClass().isBlank()) {
            text.append("Main class: ").append(projectMeta.mainClass()).append('\n');
        }
        if (!projectMeta.buildTool().isBlank()) {
            text.append("Build: ").append(projectMeta.buildTool()).append('\n');
        }
        if (!projectMeta.description().isBlank()) {
            text.append("Description: ").append(projectMeta.description()).append('\n');
        }
        text.append("Files: ").append(files.size()).append('\n');
        text.append("Chunks: ").append(chunks.size()).append("\n\n");
        text.append("File tree:\n");
        for (final FileEntry file : files) {
            text.append("- ").append(file.path()).append('\n');
        }

        int total = text.length();
        for (final FileEntry file : files) {
            if (total >= MAX_TEXT_CHARS) {
                break;
            }
            String body = file.content();
            if (body.length() > MAX_FILE_CHARS) {
                body = body.substring(0, MAX_FILE_CHARS) + "\n... [truncated]";
            }
            final int left = MAX_TEXT_CHARS - total;
            if (left < 200) {
                break;
            }
            if (body.length() > left) {
                body = body.substring(0, left) + "\n... [truncated]";
            }
            final String section = "\n--- " + file.path() + " ---\n" + body + "\n";
            text.append(section);
            total += section.length();
        }

        final String textValue = text.toString();
        final ProjectIndex index = new ProjectIndex(
                projectId == null ? "" : projectId,
                projectMeta.name(),
                Instant.now().toString(),
                files.size(),
                chunks.size(),
                textValue.length(),
                textValue,
                List.copyOf(chunks));
        indexes.put(key, index);
        return result(index);
    }

    public IndexResult get(String key) {
        final ProjectIndex index = indexes.get(key);
        return index == null ? null : result(index);
    }

    public boolean remove(String key) {
        return indexes.remove(key) != null;
    }

    public List<SearchHit> search(String key, String query, int limit) {
        final ProjectIndex index = indexes.get(key);
        if (index == null) {
            return List.of();
        }
        final List<String> terms = terms(query);
        final int max = Math.max(1, Math.min(limit <= 0 ? 8 : limit, 50));
        final List<SearchHit> hits = new ArrayList<>();
        for (final Chunk chunk : index.chunkList()) {
            final String lower = chunk.text().toLowerCase(Locale.ROOT);
            final String path = chunk.path().toLowerCase(Locale.ROOT);
            final String title = chunk.title().toLowerCase(Locale.ROOT);
            double score = 0;
            for (final String term : terms) {
                final int count = occurrences(lower, term);
                if (count > 0) {
                    score += Math.sqrt(count);
                }
                if (path.contains(term)) {
                    score += 3;
                }
                if (title.contains(term)) {
                    score += 2;
                }
            }
            if (score <= 0) {
                continue;
            }
            // Long chunks should not win just because they contain more text.
            score /= Math.sqrt(lower.length() / 800.0 + 1);
            hits.add(new SearchHit(
                    chunk.id(),
                    chunk.path(),
                    chunk.kind(),
                    chunk.title(),
                    chunk.startLine(),
                    chunk.endLine(),
                    Math.round(score * 1000) / 1000.0,
                    excerpt(chunk.text(), terms)));
        }
        hits.sort(Comparator.comparingDouble(SearchHit::score).reversed());
        return hits.size() > max ? new ArrayList<>(hits.subList(0, max)) : hits;
    }

    private static IndexResult result(ProjectIndex index) {
        return new IndexResult(
                index.projectId(),
                index.name(),
                index.generatedAt(),
                index.files(),
                index.chunks(),
                index.chars(),
                index.text());
    }

    private static List<Chunk> chunkFile(FileEntry file) {
        final List<Chunk> out = new ArrayList<>();
        final String[] lines = file.content().split("\r\n|\r|\n", -1);
        final String kind = kindOf(file.path());
        int start = 0;
        while (start < lines.length) {
            int end = start;
            int size = 0;
            while (end < lines.length && (end == start || size < CHUNK_MAX_CHARS)) {
                size += lines[end].length() + 1;
                end++;
            }
            // Prefer ending on a blank line or a closing brace when it is close.
            if (end < lines.length) {
                for (int probe = end; probe < Math.min(end + 12, lines.length); probe++) {
                    final String trimmed = lines[probe].strip();
                    if (trimmed.isEmpty() || trimmed.equals("}")) {
                        end = probe + 1;
                        break;
                    }
                }
            }
            final String text = String.join("\n", Arrays.copyOfRange(lines, start, end));
            if (!text.isBlank()) {
                out.add(new Chunk(
                        file.path() + "#" + (out.size() + 1),
                        file.path(),
                        kind,
                        titleOf(lines, start, end),
                        start + 1,
                        end,
                        text));
            }
            start = end;
        }
        return out;
    }

    private static String titleOf(String[] lines, int start, int end) {
        for (int i = start; i < end; i++) {
            final String line = lines[i].strip();
            if (line.isEmpty()) {
                continue;
            }
            return line.length() > 80 ? line.substring(0, 80) : line;
        }
        return "";
    }

    private static String kindOf(String path) {
        final String lower = path.toLowerCase(Locale.ROOT);
        final int dot = lower.lastIndexOf('.');
        final String ext = dot < 0 ? "" : lower.substring(dot + 1);
        return switch (ext) {
            case "java" -> "java";
            case "fxml" -> "fxml";
            case "css" -> "css";
            case "xml", "gradle", "kts", "properties", "yml", "yaml", "md",
                 "txt", "json", "gitignore" -> ext;
            default -> "text";
        };
    }

    private static int priority(String path) {
        final String lower = path.toLowerCase(Locale.ROOT);
        int score = 10;
        if (lower.endsWith(".fxml")) {
            score = 100;
        } else if (lower.endsWith(".java")) {
            if (lower.contains("controller")) {
                score = 90;
            } else if (lower.contains("application") || lower.contains("main")) {
                score = 85;
            } else {
                score = 70;
            }
        } else if (lower.endsWith("pom.xml")
                || lower.endsWith("build.gradle")
                || lower.endsWith("build.gradle.kts")
                || lower.endsWith("settings.gradle")
                || lower.endsWith("settings.gradle.kts")) {
            score = 60;
        } else if (lower.endsWith(".css")) {
            score = 50;
        } else if (lower.endsWith(".properties")
                || lower.endsWith(".yml")
                || lower.endsWith(".yaml")) {
            score = 40;
        } else if (lower.endsWith(".md") || lower.endsWith(".txt")) {
            score = 30;
        } else if (lower.endsWith(".json")
                || lower.endsWith(".gitignore")
                || lower.endsWith(".xml")) {
            score = 20;
        }
        if (lower.contains("/test/") || lower.contains("/tests/")) {
            score -= 25;
        }
        return score;
    }

    private static String normalizePath(String path) {
        String value = path.strip().replace('\\', '/');
        while (value.startsWith("./")) {
            value = value.substring(2);
        }
        while (value.startsWith("/")) {
            value = value.substring(1);
        }
        return value;
    }

    private static List<String> terms(String query) {
        final Set<String> out = new LinkedHashSet<>();
        final Matcher matcher = WORD.matcher(query == null ? "" : query.toLowerCase(Locale.ROOT));
        while (matcher.find()) {
            final String term = matcher.group();
            if (term.length() >= 2 && !STOP_WORDS.contains(term)) {
                out.add(term);
            }
        }
        return new ArrayList<>(out);
    }

    private static int occurrences(String text, String term) {
        int count = 0;
        int from = 0;
        while (count < 20) {
            final int at = text.indexOf(term, from);
            if (at < 0) {
                break;
            }
            count++;
            from = at + term.length();
        }
        return count;
    }

    private static String excerpt(String text, List<String> terms) {
        if (text.length() <= SEARCH_EXCERPT_CHARS) {
            return text;
        }
        int at = -1;
        final String lower = text.toLowerCase(Locale.ROOT);
        for (final String term : terms) {
            final int found = lower.indexOf(term);
            if (found >= 0 && (at < 0 || found < at)) {
                at = found;
            }
        }
        if (at < 0) {
            at = 0;
        }
        int start = Math.max(0, at - 300);
        int end = Math.min(text.length(), start + SEARCH_EXCERPT_CHARS);
        start = Math.max(0, Math.min(start, end - SEARCH_EXCERPT_CHARS));
        final String prefix = start > 0 ? "... " : "";
        final String suffix = end < text.length() ? " ..." : "";
        return prefix + text.substring(start, end) + suffix;
    }
}

package com.example.aiservice.index;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

class ProjectIndexServiceTest {
    @Test
    void indexesFilesAndSearchesRelevantChunks() {
        final ProjectIndexService service = new ProjectIndexService();
        final List<ProjectIndexService.FileEntry> files = List.of(
                new ProjectIndexService.FileEntry(
                        "src/main/resources/main.fxml",
                        "<AnchorPane><Button fx:id=\"okButton\" text=\"OK\"/></AnchorPane>"),
                new ProjectIndexService.FileEntry(
                        "src/main/java/App.java",
                        "public class App { public static void main(String[] args) {} }"));

        final ProjectIndexService.IndexResult result = service.index(
                "u:p",
                "p",
                new ProjectIndexService.ProjectMeta(
                        "Demo", "com.example", "App", "maven", "Demo project"),
                files);

        assertEquals(2, result.files());
        assertTrue(result.chunks() >= 2);
        assertTrue(result.text().contains("Package: com.example"));
        assertTrue(result.text().contains("main.fxml"));

        final var hits = service.search("u:p", "okButton", 5);
        assertFalse(hits.isEmpty());
        assertEquals("src/main/resources/main.fxml", hits.get(0).path());
        assertTrue(hits.get(0).score() > 0);
    }

    @Test
    void removesStoredIndex() {
        final ProjectIndexService service = new ProjectIndexService();
        service.index(
                "u:p",
                "p",
                null,
                List.of(new ProjectIndexService.FileEntry("a.txt", "hello world")));

        assertNotNull(service.get("u:p"));
        assertTrue(service.remove("u:p"));
        assertNull(service.get("u:p"));
        assertTrue(service.search("u:p", "hello", 5).isEmpty());
    }
}

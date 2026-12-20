package com.example.aiservice.suggestion;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;

class ProjectSuggestionServiceTest {
    @Test
    void parsesNumberedAndBulletedLines() {
        final List<String> result = ProjectSuggestionService.parse(
                "1. Add validation for the login form\n"
                        + "- Add a test for MainApp\n"
                        + "\u2022 Improve styles.css\n"
                        + "2) Extra item",
                3);
        assertEquals(
                List.of(
                        "Add validation for the login form",
                        "Add a test for MainApp",
                        "Improve styles.css"),
                result);
    }

    @Test
    void skipsEmptyAndDuplicateLines() {
        final List<String> result = ProjectSuggestionService.parse(
                "\n1. Add tests\nAdd tests\n2. Fix the build\n",
                4);
        assertEquals(List.of("Add tests", "Fix the build"), result);
    }
}

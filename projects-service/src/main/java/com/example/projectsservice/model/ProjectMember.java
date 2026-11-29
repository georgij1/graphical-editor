package com.example.projectsservice.model;

public class ProjectMember {
    public String email;
    public String role = "editor";
    public String name = "";

    public ProjectMember() {}

    public ProjectMember(String email, String role) {
        this.email = email;
        this.role = role;
    }

    public ProjectMember(String email, String role, String name) {
        this.email = email;
        this.role = role;
        this.name = name == null ? "" : name;
    }
}

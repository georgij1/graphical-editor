package com.example.projectsservice.model;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
@Table(name = "languages")
public class LanguageRecord {
    @Id
    @Column(name = "language_id", nullable = false, updatable = false)
    public String languageId;

    @Column(name = "owner_id")
    public String ownerId;

    @Column(name = "owner_email")
    public String ownerEmail;

    @Column(name = "name")
    public String name;

    @Column(name = "is_public")
    public boolean isPublic;

    @Column(name = "data", columnDefinition = "TEXT", nullable = false)
    public String data;

    @Column(name = "updated_at")
    public Instant updatedAt;

    public LanguageRecord() {}
}

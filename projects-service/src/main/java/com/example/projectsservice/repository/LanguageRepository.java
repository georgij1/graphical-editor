package com.example.projectsservice.repository;

import com.example.projectsservice.model.LanguageRecord;
import org.springframework.data.jpa.repository.JpaRepository;

import java.util.List;

public interface LanguageRepository extends JpaRepository<LanguageRecord, String> {
    List<LanguageRecord> findByOwnerIdOrIsPublicTrue(String ownerId);
}

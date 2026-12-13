import XCTest
@testable import PapericoCore

final class BibliographyExportTests: XCTestCase {
    private func samplePaper(
        id: String,
        title: String,
        authors: [String],
        year: Int?,
        venue: String,
        doi: String? = nil,
        arxivId: String? = nil,
        domainTags: [String] = []
    ) -> PaperListItem {
        PaperListItem(
            id: id, title: title, titleZh: "", authors: authors, year: year,
            domainTags: domainTags, status: "ready", projectId: nil, sourceType: "pdf_upload",
            originalFileName: "\(id).pdf", createdAt: "2026-01-01T00:00:00.000Z", lastOpenedAt: nil,
            tldr: "", narrativeSummary: "", contributions: [], difficultyEstimate: "",
            venue: venue, errorMessage: "", errorCode: nil, doi: doi, arxivId: arxivId
        )
    }

    func testBibTeXFormatsArticleConferenceEscapingAndUniqueKeys() {
        let p1 = samplePaper(
            id: "74738f30d420",
            title: "Substrate-selective catalysis & 100% yield_rate",
            authors: ["Jane Doe", "Smith, John"],
            year: 2024,
            venue: "Nature Chemistry",
            doi: "10.1038/s41557-023-01393-w",
            domainTags: ["Catalysis", "HTE"]
        )
        let p2 = samplePaper(
            id: "74738f999999",
            title: "Retrosynthesis Planning via Search",
            authors: ["Jane Doe"],
            year: 2024,
            venue: "NeurIPS Proceedings",
            arxivId: "2401.12345"
        )

        let bib = BibliographyExportFormatter.bibtex([p1, p2])
        XCTAssertTrue(bib.contains("@article{doe2024_74738f,"))
        XCTAssertTrue(bib.contains("@inproceedings{doe2024_74738f_2,"))
        XCTAssertTrue(bib.contains(#"title = {{Substrate-selective catalysis \& 100\% yield\_rate}}"#))
        XCTAssertTrue(bib.contains("author = {Jane Doe and Smith, John}"))
        XCTAssertTrue(bib.contains("journal = {Nature Chemistry}"))
        XCTAssertTrue(bib.contains("booktitle = {NeurIPS Proceedings}"))
        XCTAssertTrue(bib.contains("doi = {10.1038/s41557-023-01393-w}"))
        XCTAssertTrue(bib.contains("eprint = {2401.12345}"))
        XCTAssertTrue(bib.contains("archivePrefix = {arXiv}"))
    }

    func testRISFormatsAuthorsTagsAndMissingFieldsSafely() {
        let p = samplePaper(
            id: "abc123",
            title: "Minimal Paper\nTitle",
            authors: ["Alice", "Bob"],
            year: nil,
            venue: "",
            doi: nil,
            arxivId: "2305.00001",
            domainTags: ["ML", "Chemistry"]
        )
        let ris = BibliographyExportFormatter.ris([p])
        XCTAssertTrue(ris.contains("TY  - JOUR"))
        XCTAssertTrue(ris.contains("TI  - Minimal Paper Title"))
        XCTAssertTrue(ris.contains("AU  - Alice\nAU  - Bob"))
        XCTAssertFalse(ris.contains("PY  -"))
        XCTAssertFalse(ris.contains("DO  -"))
        XCTAssertTrue(ris.contains("N1  - arXiv:2305.00001"))
        XCTAssertTrue(ris.contains("KW  - ML\nKW  - Chemistry"))
        XCTAssertTrue(ris.contains("ER  - "))
    }

    func testNoteFilenameSanitizesAndDisambiguatesCollisions() {
        let paper = samplePaper(id: "p1", title: "Paper", authors: [], year: 2024, venue: "")
        let n1 = Note(id: "n1", paperId: "p1", title: "A/B: Note?", markdownContent: "1", createdAt: "", updatedAt: "")
        let n2 = Note(id: "n2", paperId: "p1", title: "A/B: Note?", markdownContent: "2", createdAt: "", updatedAt: "")
        var seen: Set<String> = []
        XCTAssertEqual(BibliographyExportFormatter.noteFilename(for: paper, note: n1, existingNames: &seen), "A-B- Note.md")
        XCTAssertEqual(BibliographyExportFormatter.noteFilename(for: paper, note: n2, existingNames: &seen), "A-B- Note-2.md")
    }
}

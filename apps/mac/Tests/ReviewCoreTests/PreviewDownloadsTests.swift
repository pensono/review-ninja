import Foundation
import ReviewCore
import Testing

@Suite struct PreviewDownloadsTests {
    @Test func sanitizesSuggestedFilenamesAndRejectsTraversal() {
        #expect(PreviewDownloadFilename.sanitize("report.csv") == "report.csv")
        #expect(PreviewDownloadFilename.sanitize("../../etc/passwd") == "passwd")
        #expect(PreviewDownloadFilename.sanitize("C:\\Users\\demo\\file:1.txt") == "file-1.txt")
        #expect(PreviewDownloadFilename.sanitize("") == "download")
        #expect(PreviewDownloadFilename.sanitize("   ") == "download")
        #expect(PreviewDownloadFilename.sanitize("..") == "download")
    }

    @Test func picksCollisionFreeNamesPreservingSimpleAndCompoundExtensions() {
        let dir = URL(fileURLWithPath: "/tmp/downloads", isDirectory: true)
        var taken: Set<String> = [
            "/tmp/downloads/report.csv",
            "/tmp/downloads/report (1).csv",
            "/tmp/downloads/archive.tar.gz",
            "/tmp/downloads/README",
        ]
        let exists: (URL) -> Bool = { taken.contains($0.path) }

        #expect(
            PreviewDownloadFilename.uniqueURL(in: dir, suggestedFilename: "fresh.pdf", exists: exists).lastPathComponent
                == "fresh.pdf"
        )
        #expect(
            PreviewDownloadFilename.uniqueURL(in: dir, suggestedFilename: "report.csv", exists: exists).lastPathComponent
                == "report (2).csv"
        )
        #expect(
            PreviewDownloadFilename.uniqueURL(in: dir, suggestedFilename: "archive.tar.gz", exists: exists)
                .lastPathComponent == "archive (1).tar.gz"
        )
        #expect(
            PreviewDownloadFilename.uniqueURL(in: dir, suggestedFilename: "README", exists: exists).lastPathComponent
                == "README (1)"
        )
        taken.insert("/tmp/downloads/.env")
        #expect(
            PreviewDownloadFilename.uniqueURL(in: dir, suggestedFilename: ".env", exists: exists).lastPathComponent
                == ".env (1)"
        )
    }

    @Test func detectsAttachmentContentDispositionHeader() {
        #expect(PreviewDownloadFilename.isAttachmentContentDisposition("attachment"))
        #expect(PreviewDownloadFilename.isAttachmentContentDisposition("ATTACHMENT; filename=\"a.csv\""))
        #expect(PreviewDownloadFilename.isAttachmentContentDisposition("  attachment ; filename*=UTF-8''a.csv"))
        #expect(!PreviewDownloadFilename.isAttachmentContentDisposition("inline; filename=\"a.pdf\""))
        #expect(!PreviewDownloadFilename.isAttachmentContentDisposition(nil))
        #expect(!PreviewDownloadFilename.isAttachmentContentDisposition(""))
    }
}

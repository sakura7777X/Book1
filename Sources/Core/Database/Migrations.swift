import GRDB

enum Migrations {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        // v1：与规格书第 3 节逐字一致。
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
            CREATE TABLE books (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                author TEXT,
                format TEXT NOT NULL,
                filePath TEXT NOT NULL,
                coverPath TEXT,
                fileSize INTEGER NOT NULL,
                encoding TEXT,
                totalWordCount INTEGER DEFAULT 0,
                addedAt REAL NOT NULL,
                lastOpenedAt REAL,
                readingSeconds INTEGER DEFAULT 0
            );

            CREATE TABLE txt_chapters (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                bookId TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                chapterIndex INTEGER NOT NULL,
                title TEXT NOT NULL,
                byteOffset INTEGER NOT NULL,
                byteLength INTEGER NOT NULL
            );
            CREATE INDEX idx_txt_chapters_book ON txt_chapters(bookId, chapterIndex);

            CREATE TABLE reading_progress (
                bookId TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
                locatorJSON TEXT NOT NULL,
                progression REAL NOT NULL DEFAULT 0,
                updatedAt REAL NOT NULL
            );

            CREATE TABLE highlights (
                id TEXT PRIMARY KEY,
                bookId TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                locatorJSON TEXT NOT NULL,
                selectedText TEXT NOT NULL,
                note TEXT,
                colorHex TEXT NOT NULL,
                createdAt REAL NOT NULL
            );
            CREATE INDEX idx_highlights_book ON highlights(bookId);
            """)
        }

        // v2：顶栏书签按钮需要的表，以及书架搜索用的 FTS5 索引。
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
            CREATE TABLE bookmarks (
                id TEXT PRIMARY KEY,
                bookId TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                locatorJSON TEXT NOT NULL,
                chapterTitle TEXT,
                excerpt TEXT,
                progression REAL NOT NULL DEFAULT 0,
                createdAt REAL NOT NULL
            );
            CREATE INDEX idx_bookmarks_book ON bookmarks(bookId, progression);

            CREATE VIRTUAL TABLE book_search USING fts5(bookId UNINDEXED, content, tokenize = 'unicode61');
            """)
        }

        return migrator
    }
}

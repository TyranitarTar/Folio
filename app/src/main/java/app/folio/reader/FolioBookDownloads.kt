package app.folio.reader

import android.content.Context
import android.net.Uri
import android.os.SystemClock
import java.io.File
import java.net.URI
import java.security.MessageDigest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

internal data class FolioBookDownload(
    val id: String,
    val title: String,
    val url: String,
    val bytes: Long,
    val sha256: String,
    val androidId: String,
    val editionId: String?,
    val revision: Long?,
) {
    fun installedIn(books: List<Audiobook>): Audiobook? = books.firstOrNull { book ->
        if (editionId != null && revision != null) book.editionId == editionId && book.editionRevision >= revision
        else book.id == androidId
    }
}

internal object FolioBookDownloads {
    private val bookId = Regex("[a-z0-9-]{1,60}")
    private val digest = Regex("[a-f0-9]{64}")

    fun catalogue(context: Context): List<FolioBookDownload> {
        val source = context.assets.open("foliobook-catalogue.json").use { it.readBytes() }
        val data = BoundedJson.objectFrom(source, 16_384, 8, 400)
        require(data.getInt("schema") == 1) { "This FolioBook catalogue version is unsupported." }
        val books = data.getJSONArray("books")
        require(books.length() in 1..20) { "The FolioBook catalogue is invalid." }
        return List(books.length()) { index ->
            val book = books.getJSONObject(index)
            val edition = book.optString("editionId").ifBlank { null }
            val revision = if (book.has("revision")) book.getLong("revision") else null
            require(if (edition == null) revision == null else edition.startsWith("folio-") &&
                edition.removePrefix("folio-").matches(digest) && revision != null && revision > 0) {
                "A FolioBook edition is invalid."
            }
            FolioBookDownload(
                id = book.getString("id").also { require(it.matches(bookId)) },
                title = book.getString("title").also { require(it.isNotBlank() && it.length <= 160) },
                url = checkedURL(book.getString("url")),
                bytes = book.getLong("bytes").also { require(it in 1..2_147_483_647L) },
                sha256 = book.getString("sha256").also { require(it.matches(digest)) },
                androidId = book.getString("androidId").also { require(it.matches(digest)) },
                editionId = edition,
                revision = revision,
            )
        }.also { require(it.map(FolioBookDownload::id).distinct().size == it.size) }
    }

    suspend fun download(context: Context, store: AudiobookStore, book: FolioBookDownload,
                         progress: suspend (Long) -> Unit): Audiobook = withContext(Dispatchers.IO) {
        val requiredSpace = book.bytes * 2 + 32L * 1024 * 1024
        require(context.cacheDir.usableSpace >= requiredSpace) { "Free more space on this device to download and import the FolioBook." }
        val file = File.createTempFile("foliobook-", ".foliobook", context.cacheDir)
        try {
            fetch(book, file, progress)
            currentCoroutineContext().ensureActive()
            store.importBundle(Uri.fromFile(file))
        } finally {
            file.delete()
        }
    }

    private suspend fun fetch(book: FolioBookDownload, file: File, progress: suspend (Long) -> Unit) {
        val connection = VoicePackHttp.open(checkedURL(book.url), userAgent = "Folio book downloads")
        try {
            require(connection.responseCode == 200) { "GitHub could not deliver this book. Try again in a moment." }
            require(connection.contentLengthLong == -1L || connection.contentLengthLong == book.bytes) {
                "The FolioBook download size has changed."
            }
            val hash = MessageDigest.getInstance("SHA-256")
            var count = 0L
            var lastUpdate = 0L
            connection.inputStream.use { input ->
                file.outputStream().buffered().use { output ->
                    val buffer = ByteArray(128 * 1024)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = input.read(buffer)
                        if (read < 0) break
                        count += read
                        require(count <= book.bytes) { "The FolioBook is larger than expected." }
                        hash.update(buffer, 0, read)
                        output.write(buffer, 0, read)
                        val now = SystemClock.elapsedRealtime()
                        if (now - lastUpdate >= 200L) {
                            progress(count)
                            lastUpdate = now
                        }
                    }
                }
            }
            require(count == book.bytes && hash.digest().joinToString("") { "%02x".format(it) } == book.sha256) {
                "The FolioBook download did not match its saved checksum or size."
            }
            progress(count)
        } finally {
            connection.disconnect()
        }
    }

    private fun checkedURL(raw: String): String {
        val url = VoicePackCatalog.url(raw)
        val path = URI(url).path
        require(path.substringBeforeLast('/') == "/TyranitarTar/Folio/releases/download/foliobooks-v1" &&
            path.endsWith(".foliobook")) { "The FolioBook has an invalid download address." }
        return url
    }
}

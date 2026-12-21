@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)

package app.folio.reader

import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Book
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Headphones
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun FolioBookDownloadsSheet(store: AudiobookStore, read: (String) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val books by store.books.collectAsStateWithLifecycle()
    val catalogue = remember(context) { runCatching { FolioBookDownloads.catalogue(context) } }
    val scope = rememberCoroutineScope()
    var downloading by remember { mutableStateOf<FolioBookDownload?>(null) }
    var received by remember { mutableLongStateOf(0L) }
    var failure by remember { mutableStateOf<String?>(null) }
    var operation by remember { mutableStateOf<Job?>(null) }

    ModalBottomSheet(onDismissRequest = close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("FolioBook downloads", style = MaterialTheme.typography.headlineSmall)
            Text("Each FolioBook includes the eBook and its synchronized audiobook.",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            catalogue.getOrElse {
                Text("The FolioBook catalogue is unavailable.", color = MaterialTheme.colorScheme.error)
                emptyList()
            }.forEach { book ->
                Surface(shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceVariant) {
                    Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Icon(Icons.Outlined.Book, null, tint = MaterialTheme.colorScheme.primary)
                            Text(book.title, style = MaterialTheme.typography.titleMedium)
                        }
                        val imported = book.installedIn(books)
                        if (imported != null) {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                imported.bookId?.let { id ->
                                    TextButton(onClick = { close(); read(id) }) { Text("Read") }
                                }
                                FilledTonalButton(onClick = { close(); openAudiobook(context, imported.id) }) {
                                    Icon(Icons.Outlined.Headphones, null, Modifier.padding(end = 6.dp))
                                    Text("Listen")
                                }
                            }
                        } else if (downloading?.id == book.id) {
                            if (received >= book.bytes) Text("Verifying and importing", style = MaterialTheme.typography.bodySmall)
                            else LinearProgressIndicator(progress = { received.toFloat() / book.bytes }, modifier = Modifier.fillMaxWidth())
                            TextButton(onClick = { operation?.cancel() }) { Text("Cancel download") }
                        } else {
                            FilledTonalButton(enabled = downloading == null, onClick = {
                                downloading = book
                                received = 0
                                failure = null
                                operation = scope.launch {
                                    try {
                                        FolioBookDownloads.download(context, store, book) { count ->
                                            withContext(Dispatchers.Main.immediate) { received = count }
                                        }
                                    } catch (cancelled: CancellationException) {
                                        throw cancelled
                                    } catch (error: Exception) {
                                        failure = error.localizedMessage ?: "The FolioBook could not be downloaded."
                                    } finally {
                                        downloading = null
                                        operation = null
                                    }
                                }
                            }) {
                                Icon(Icons.Outlined.Download, null, Modifier.padding(end = 6.dp))
                                Text("Download ${Formatter.formatShortFileSize(context, book.bytes)}")
                            }
                        }
                    }
                }
            }
            failure?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }
}

package app.folio.reader

import android.app.Activity
import android.content.Intent
import android.view.WindowManager
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import org.json.JSONObject

@OptIn(ExperimentalMaterial3Api::class)
@Composable internal fun PicoDiagnosticsPanel(backend:String="pico",close:()->Unit) {
    val context=LocalContext.current
    val state by PicoBenchmarks.state.collectAsStateWithLifecycle()
    val lifecycle=LocalLifecycleOwner.current
    var extended by remember { mutableStateOf(false) }
    var audible by remember { mutableStateOf(true) }
    val label=SpeechSettings(backend=backend).engineLabel
    var wordTarget by remember { mutableIntStateOf(SpeechSettings.load(context).passageTargetWords) }
    var preload by remember { mutableIntStateOf(SpeechSettings.load(context).lookaheadPassages) }
    var playback by remember { mutableFloatStateOf(SpeechSettings.load(context).rate) }
    var startup by remember { mutableIntStateOf(SpeechSettings.load(context).startBufferSeconds) }
    var compare by remember { mutableStateOf(false) }
    var elapsed by remember { mutableLongStateOf(0) }
    LaunchedEffect(backend) { PicoBenchmarks.loadReport(context,backend) }
    LaunchedEffect(state.running,state.startedAt) {
        do { elapsed=if(state.startedAt>0)((if(state.running)android.os.SystemClock.elapsedRealtime() else state.finishedAt)-state.startedAt).coerceAtLeast(0)/1000 else 0
            if(state.running)kotlinx.coroutines.delay(1000)
        } while(state.running)
    }
    DisposableEffect(state.running) {
        val window=(context as? Activity)?.window
        val alreadyOn=((window?.attributes?.flags ?: 0) and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)!=0
        if(state.running)window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose { if(state.running && !alreadyOn)window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
    }
    DisposableEffect(lifecycle) {
        val observer=LifecycleEventObserver { _,event->if(event==Lifecycle.Event.ON_STOP)PicoBenchmarks.cancel() }
        lifecycle.lifecycle.addObserver(observer)
        onDispose { lifecycle.lifecycle.removeObserver(observer);PicoBenchmarks.cancel() }
    }
    ModalBottomSheet(onDismissRequest={ if(state.running)PicoBenchmarks.cancel();close() },sheetState=rememberModalBottomSheetState(skipPartiallyExpanded=true)) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),verticalArrangement=Arrangement.spacedBy(12.dp)) {
            Text("$label performance test",style=MaterialTheme.typography.headlineSmall)
            Text("Tests your passage size, lookahead and startup buffer; optional comparison tests threads. The optional live trial plays audio while generating upcoming passages. Stop narration first; this may take several minutes.")
            if(!state.running) {
                ChoiceRow("Target words (nearest sentence)",SpeechBufferConfiguration.words,if(wordTarget==0)"Default" else "$wordTarget") { wordTarget=it.toIntOrNull() ?: 0 }
                ChoiceRow("Maximum lookahead passages",SpeechBufferConfiguration.lookahead,"$preload") { preload=it.toInt() }
                ChoiceRow("Startup buffer (seconds)",SpeechBufferConfiguration.startup,"$startup") { startup=it.toInt() }
                Text("Chunk size sets words per generated passage. Lookahead is a capacity limit; playback starts when the audio-time target or safe buffer limit is reached.",style=MaterialTheme.typography.bodySmall)
                Row(verticalAlignment=androidx.compose.ui.Alignment.CenterVertically) {Checkbox(compare,{compare=it});Text("Compare 1–8 threads (longer)")}
                ChoiceRow("Playback speed",SpeechBufferConfiguration.speeds,"$playback") { playback=it.toFloat() }
            }
            if(!state.running)Row(verticalAlignment=androidx.compose.ui.Alignment.CenterVertically) {
                Checkbox(checked=audible,onCheckedChange={audible=it})
                Text("Include audible live playback trial")
            }
            if(!state.running && audible && backend.isP4) Row(verticalAlignment=androidx.compose.ui.Alignment.CenterVertically) {
                Checkbox(checked=extended,onCheckedChange={extended=it})
                Text("Extended trial · 60 passages with thermal and memory samples")
            }
            if(state.running) {
                Text("${state.phase} · ${elapsed}s elapsed · ${state.completed}/${state.total} milestones",style=MaterialTheme.typography.bodySmall)
                if(state.phase=="Loading / warm-up")LinearProgressIndicator(Modifier.fillMaxWidth())
                else LinearProgressIndicator(progress={if(state.total>0)state.completed.toFloat()/state.total else 0f},modifier=Modifier.fillMaxWidth())
            }
            if(state.backend==backend && state.message.isNotBlank())Text(state.message)
            Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                Button(onClick={PicoBenchmarks.start(context,backend,wordTarget,preload,playback,audible,startup,compare,extended && audible)},enabled=!state.running) { Text(if(compare)"Compare settings" else "Test current settings") }
                if(state.running)OutlinedButton(onClick={PicoBenchmarks.cancel()}) { Text("Cancel") }
            }
            state.report?.takeIf { state.backend==backend }?.let { report ->
                val trials=remember(report){JSONObject(report).getJSONArray("trials")}
                val actual=remember(report){JSONObject(report).optJSONArray("actualWordCounts")?.let{a->(0 until a.length()).map{a.getInt(it)}}.orEmpty()}
                if(actual.isNotEmpty())Text("Actual chunks: ${actual.minOrNull()}–${actual.maxOrNull()} words (sentence and character bounds apply)",style=MaterialTheme.typography.bodySmall)
                Text("Thread count · generation time · audio per second",style=MaterialTheme.typography.titleSmall)
                listOf(1,2,3,4,6,8).forEach { count ->
                    val items=(0 until trials.length()).map{trials.getJSONObject(it)}.filter{it.getInt("threads")==count}
                    if(items.isNotEmpty())Text(String.format(java.util.Locale.ENGLISH,"%d threads · %.2f s · %.2f×",count,
                        items.map{it.getDouble("wallMillis")}.average()/1000,1.0/items.map{it.getDouble("rtf")}.average()))
                }
                Text("Higher is faster. Aim for 2.5× generation for 2× playback with headroom. Heat can reduce speed.",style=MaterialTheme.typography.bodySmall)
                val simulation=remember(report) { JSONObject(report).optJSONObject("bufferSimulation") }
                simulation?.let { row ->
                    val speed=row.optDouble("audioSeconds")/row.optDouble("generationSeconds")
                    if(speed.isFinite()) {
                        Text("%.2f× generation · %d threads".format(speed,row.optInt("threads")),style=MaterialTheme.typography.titleMedium)
                        Text(when {
                            speed>=2.5 && row.optInt("simulatedStalls")==0 -> "Promising for 2×. Confirm with a longer listening session."
                            speed>=2.0 -> "Limited margin for 2×. Try a slower speed if playback stalls."
                            else -> "Below 2×. Prepare chapter audio ahead for faster playback."
                        })
                        if(row.optInt("threads") in 1..8) OutlinedButton(onClick={
                            val saved=SpeechSettings.load(context)
                            if(saved.backend==backend) SpeechController.settings(context,saved.withThreads(row.getInt("threads")))
                        }, enabled=!state.running){Text("Use tested CPU setting")}
                    }
                    Text("${row.optInt("actualWords")} words · ${row.optInt("preloadedPassages")} maximum lookahead · ${row.optDouble("playbackRate")}×")
                    Text("Simulated buffering: ${row.optInt("simulatedStalls")} stalls · ${"%.1f".format(row.optDouble("simulatedStallSeconds"))} s")
                    Text("Startup target: ${row.optInt("startupBufferSeconds")} seconds · ${row.optInt("initialPreloadedPassages")} passages initially prepared")
                    Text("Generation is measured; playback consumption is simulated. This does not test audio output or Bluetooth.",style=MaterialTheme.typography.bodySmall)
                    OutlinedButton(onClick={SpeechController.settings(context,SpeechSettings.load(context).copy(passageTargetWords=row.optInt("requestedWords"),lookaheadPassages=row.optInt("preloadedPassages",4),startBufferSeconds=row.optInt("startupBufferSeconds",12)))},enabled=!state.running) { Text("Use tested chunk and buffer settings") }
                }
                remember(report){JSONObject(report).optJSONObject("livePlayback")}?.let { row ->
                    val throughput=row.optDouble("audioSeconds")/row.optDouble("generationSeconds")
                    if(throughput.isFinite()) Text("Live generation %.2f× · %d passages".format(throughput,row.optJSONArray("passages")?.length() ?: 0))
                    Text("Startup: ${"%.1f".format(row.optDouble("startupWallSeconds"))} s · ${row.optInt("preloadedPassages")} passages initially ready")
                    Text("Live audio: ${row.optDouble("appliedPlaybackRate")}× · ${row.optInt("queueWaits")} queue waits · ${"%.1f".format(row.optDouble("queueWaitSeconds"))} s")
                    Text("${row.optInt("generationOverlappedPlayback")} passages generated while playback was active. Completion callbacks measure queue starvation, not acoustic or Bluetooth delay.",style=MaterialTheme.typography.bodySmall)
                }
                OutlinedButton(onClick={ context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,report),"Share $label report")) }) { Text("Share diagnostics report") }
            }
        }
    }
}

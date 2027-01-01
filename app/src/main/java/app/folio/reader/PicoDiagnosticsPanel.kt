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
    var length by remember { mutableStateOf("12 passages") }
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
                if(backend=="plapre4" && android.os.Process.is64Bit()){
                    OutlinedButton(onClick={PicoBenchmarks.gpu(context)},enabled=!SpeechController.serviceRunning){Text("Compare CPU and Vulkan GPU")}
                    Text("Experimental · two full-model passages on each processor. Keep Folio open. Narration stays on CPU.",style=MaterialTheme.typography.bodySmall)
                }
                ChoiceRow("Target words (nearest sentence)",SpeechBufferConfiguration.words,if(wordTarget==0)"Default" else "$wordTarget") { wordTarget=it.toIntOrNull() ?: 0 }
                ChoiceRow("Maximum lookahead passages",SpeechBufferConfiguration.lookahead,"$preload") { preload=it.toInt() }
                ChoiceRow("Startup buffer (seconds)",SpeechBufferConfiguration.startup,"$startup") { startup=it.toInt() }
                Text("The 12-passage test starts after at most three passages. Chunk size sets words per generated passage. Lookahead is a capacity limit; playback starts when the audio-time target or safe buffer limit is reached.",style=MaterialTheme.typography.bodySmall)
                Row(verticalAlignment=androidx.compose.ui.Alignment.CenterVertically) {Checkbox(compare,{compare=it});Text(when(backend){"plapre4"->"Compare workers and threads (longer)";"plapre4nano"->"Compare 1–4 threads";else->"Compare 1–8 threads (longer)"})}
                ChoiceRow("Playback speed",SpeechBufferConfiguration.speeds,"$playback") { playback=it.toFloat() }
            }
            if(!state.running)Row(verticalAlignment=androidx.compose.ui.Alignment.CenterVertically) {
                Checkbox(checked=audible,onCheckedChange={audible=it})
                Text("Include audible live playback trial")
            }
            if(!state.running && audible && backend.isP4) {
                ChoiceRow("Live trial · includes heat and memory samples",listOf("12 passages","60 passages","10 min","30 min"),length){length=it}
                if(length.endsWith("min")) Text("Timing starts after buffering. Leave the test open until the last passage finishes.")
            }
            if(state.running) {
                Text("${state.phase} · ${elapsed}s elapsed · ${state.completed}/${state.total} milestones",style=MaterialTheme.typography.bodySmall)
                if(state.phase=="Loading / warm-up")LinearProgressIndicator(Modifier.fillMaxWidth())
                else LinearProgressIndicator(progress={if(state.total>0)state.completed.toFloat()/state.total else 0f},modifier=Modifier.fillMaxWidth())
            }
            if(state.backend==backend && state.message.isNotBlank())Text(state.message)
            Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                Button(onClick={PicoBenchmarks.start(context,backend,wordTarget,preload,playback,audible,startup,compare,length=="60 passages" && audible,if(audible && length.endsWith("min"))length.substringBefore(" ").toInt() else 0)},enabled=!state.running) { Text(if(compare)"Compare settings" else "Test current settings") }
                if(state.running)OutlinedButton(onClick={PicoBenchmarks.cancel()}) { Text("Cancel") }
            }
            state.report?.takeIf { state.backend==backend }?.let { report ->
                val trials=remember(report){JSONObject(report).getJSONArray("trials")}
                val actual=remember(report){JSONObject(report).optJSONArray("actualWordCounts")?.let{a->(0 until a.length()).map{a.getInt(it)}}.orEmpty()}
                if(actual.isNotEmpty())Text("Actual chunks: ${actual.minOrNull()}–${actual.maxOrNull()} words (sentence and character bounds apply)",style=MaterialTheme.typography.bodySmall)
                Text("Generation capacity",style=MaterialTheme.typography.titleSmall)
                (0 until trials.length()).map{trials.getJSONObject(it)}.groupBy{it.optInt("workers",1) to it.getInt("threads")}.forEach { (key,items)->
                    val speed=1.0/items.map{it.getDouble("rtf")}.average()
                    val capacity=items.size/items.sumOf{1.0/it.optDouble("wpm")}
                    val label=if(capacity.isFinite())" · %.0f WPM".format(capacity) else ""
                    Text("${key.first} × ${key.second} threads · %.2f×".format(speed)+label+if(items.any{it.optBoolean("limited")})" · "+items.map{it.optString("reason","limited")}.filter{it.isNotBlank()}.distinct().joinToString() else "")
                }
                Text("Generation capacity excludes playback. The live trial includes pauses and buffering.",style=MaterialTheme.typography.bodySmall)
                val simulation=remember(report) { JSONObject(report).optJSONObject("bufferSimulation") }
                simulation?.let { row ->
                    val speed=row.optDouble("audioSeconds")/row.optDouble("generationSeconds")
                    if(speed.isFinite()) {
                        Text("%.2f× · %d worker(s) × %d threads".format(speed,row.optInt("workers",1),row.optInt("threads")),style=MaterialTheme.typography.titleMedium)
                        val capacity=row.optDouble("capacityWpm")
                        if(capacity.isFinite()) {
                            Text("%.0f WPM generated · %.0f WPM at selected playback speed before stalls".format(capacity,row.getDouble("pacedWpm")))
                            Text("Goal 400 WPM · Stretch 500 WPM")
                        }
                        if(row.optInt("threads") in 1..8) OutlinedButton(onClick={
                            val saved=SpeechSettings.load(context)
                            if(saved.backend==backend) SpeechController.settings(context,saved.withThreads(row.getInt("threads")).let{if(backend=="plapre4")it.copy(fullWorkers=row.optInt("workers",1)) else it})
                        }, enabled=!state.running){Text("Use tested CPU setting")}
                    }
                    Text("${row.optInt("actualWords")} words · ${row.optInt("preloadedPassages")} maximum lookahead · ${row.optDouble("playbackRate")}×")
                    if(row.optString("reason").isNotBlank())Text("Simulation limited by "+row.optString("reason"))
                    Text("Simulated buffering: ${row.optInt("simulatedStalls")} stalls · ${"%.1f".format(row.optDouble("simulatedStallSeconds"))} s")
                    Text("Startup target: ${row.optInt("startupBufferSeconds")} seconds · ${row.optInt("initialPreloadedPassages")} passages initially prepared")
                    Text("Generation is measured; playback consumption is simulated. This does not test audio output or Bluetooth.",style=MaterialTheme.typography.bodySmall)
                    OutlinedButton(onClick={SpeechController.settings(context,SpeechSettings.load(context).copy(passageTargetWords=row.optInt("requestedWords"),lookaheadPassages=row.optInt("preloadedPassages",4),startBufferSeconds=row.optInt("startupBufferSeconds",12),bufferProfile=if(backend.isP4)4 else SpeechSettings.load(context).bufferProfile))},enabled=!state.running) { Text("Use tested chunk and buffer settings") }
                }
                remember(report){JSONObject(report).optJSONObject("livePlayback")}?.let { row ->
                    if(row.has("deliveredWpm"))Text("%.0f WPM heard including waits".format(row.getDouble("deliveredWpm")),style=MaterialTheme.typography.titleMedium)
                    if(row.has("playedCount"))Text("%d passages · %.1f minutes played".format(row.getInt("playedCount"),row.getDouble("playbackWallSeconds")/60))
                    if(row.optBoolean("limited"))Text("Reduced workers during trial · "+row.optString("reason","pressure"))
                    val samples=JSONObject(report).optJSONArray("deviceSamples")
                    if(samples!=null && samples.length()>0 && backend=="plapre4"){
                        val counts=(0 until samples.length()).map{samples.getJSONObject(it).optInt("activeWorkers",1)}
                        Text("Sampled worker count · "+counts.fold(mutableListOf<Int>()){a,n->if(a.lastOrNull()!=n)a.add(n);a}.joinToString(" → "))
                    }
                    row.optJSONArray("pace")?.let{pace->
                        if(pace.length()>1){
                            val values=(0 until pace.length()).map{pace.getDouble(it).toFloat()}
                            val ink=MaterialTheme.colorScheme.primary
                            Text("Listening pace · five-passage intervals · %.0f–%.0f WPM".format(values.min(),values.max()),style=MaterialTheme.typography.bodySmall)
                            androidx.compose.foundation.Canvas(Modifier.fillMaxWidth().height(64.dp)){
                                val scale=size.height/values.max().coerceAtLeast(1f)
                                val step=size.width/(values.size-1)
                                for(i in 1 until values.size)drawLine(ink,androidx.compose.ui.geometry.Offset((i-1)*step,size.height-values[i-1]*scale),androidx.compose.ui.geometry.Offset(i*step,size.height-values[i]*scale),2.dp.toPx())
                            }
                        }
                    }
                    val throughput=row.optDouble("audioSeconds")/row.optDouble("generationSeconds")
                    if(throughput.isFinite()) Text("Live generation %.2f× · %d passages".format(throughput,row.optJSONArray("passages")?.length() ?: 0))
                    Text("Startup: ${"%.1f".format(row.optDouble("startupWallSeconds"))} s · ${row.optInt("preloadedPassages")} passages initially ready")
                    Text("Live audio: ${row.optDouble("appliedPlaybackRate")}× · ${row.optInt("queueWaits")} queue waits · ${"%.1f".format(row.optDouble("queueWaitSeconds"))} s")
                    Text("${row.optInt("generationOverlappedPlayback")} passages generated while playback was active. Completion callbacks measure queue starvation, not acoustic or Bluetooth delay.",style=MaterialTheme.typography.bodySmall)
                }
                OutlinedButton(onClick={ context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,if(report.length<160000)report else JSONObject(report).apply{optJSONObject("livePlayback")?.remove("passages");put("details","Per-passage timings omitted for Android sharing limits.")}.toString()),"Share $label report")) }) { Text("Share diagnostics report") }
            }
        }
    }
}

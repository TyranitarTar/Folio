package app.folio.reader

import android.content.Intent
import android.provider.Settings
import android.speech.tts.TextToSpeech
import java.util.Locale
import kotlin.math.roundToInt
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import org.readium.r2.shared.publication.Locator

/** Opening or closing these controls never starts or resets narration. */
@Composable
@OptIn(ExperimentalLayoutApi::class)
fun SpeechPanel(bookId: String, currentLocator: Locator?, settingsOnly: Boolean = false, onAcceptedStart: () -> Unit = {}, onReadFromHere: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val state by SpeechController.state.collectAsStateWithLifecycle()
    val app=context.applicationContext as FolioApp
    val packStates by app.voicePacks.states.collectAsStateWithLifecycle()
    var packsOpen by remember { mutableStateOf(false) }
    var diagnosticsOpen by remember { mutableStateOf(false) }
    var settings by remember { mutableStateOf(SpeechSettings.load(context)) }
    var voices by remember { mutableStateOf<List<SpeechVoice>>(emptyList()) }
    var probing by remember { mutableStateOf(true) }
    var voiceMenu by remember { mutableStateOf(false) }
    var settingsError by remember { mutableStateOf<String?>(null) }
    val thisBook = state.bookId == bookId
    val pack=app.voicePacks.forBackend(settings.backend)
    val localReady=!settings.isLocal || pack?.let { packStates[it.id]?.phase=="Ready" }==true
    val localVoices = when (settings.backend) {
        "plapre4nano","plapre4" -> listOf(SpeechVoice("0","Freja"),SpeechVoice("1","Søren"))
        "pico", "plapre3" -> PicoEngine.voiceNames.mapIndexed { i, label -> SpeechVoice(i.toString(), label) }
        "supertonic" -> SupertonicEngine.voices.map { SpeechVoice(it.id.toString(), it.label) }
        "kokoro" -> KokoroEngine.voices.map { SpeechVoice(it.id.toString(), it.label) }
        else -> emptyList()
    }
    DisposableEffect(context) {
        var probe: TextToSpeech? = null
        probe = TextToSpeech(context) { status -> scope.launch {
            if (status == TextToSpeech.SUCCESS) {
                voices = probe?.voices.orEmpty().filter { it.locale.language == "en" && !it.isNetworkConnectionRequired &&
                    !it.features.orEmpty().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) }
                    .sortedWith(compareByDescending<android.speech.tts.Voice> { it.quality }.thenByDescending { it.locale.country == "GB" }.thenBy { it.name })
                    .map { SpeechVoice(it.name, "${it.locale.getDisplayName(Locale.ENGLISH)} · ${it.name}") }
            }
            probing = false
        } }
        onDispose { probe?.shutdown(); probe = null }
    }
    LaunchedEffect(state.voices) { if (state.backend == "android" && state.voices.isNotEmpty()) voices = state.voices }
    LaunchedEffect(context) { SpeechController.loadFollow(context) }
    LaunchedEffect(state.error) { if(state.error!=null)settings=SpeechSettings.load(context) }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(if (settingsOnly) "Speech settings" else "Read aloud", style = MaterialTheme.typography.headlineSmall)
        if (!settingsOnly) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Button(onClick = {
                if(!localReady){packsOpen=true;return@Button}
                if (thisBook && !state.finished && state.error == null) {
                    if (state.playing || state.preparing) SpeechController.pause(context)
                    else { SpeechController.resume(context); onAcceptedStart() }
                } else { SpeechController.start(context, bookId); onAcceptedStart() }
            }, modifier = Modifier.weight(1f)) {
                Text(if(!localReady)"Download voice pack" else if (thisBook && state.playing) "Pause" else "Resume listening")
            }
            OutlinedButton(onClick = { if(localReady)onReadFromHere() else packsOpen=true },
                enabled = currentLocator != null, modifier = Modifier.weight(1f)) { Text("Read from here") }
        }
        if (thisBook) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            IconButton(onClick = { SpeechController.previous(context) }, enabled = !state.preparing) {
                Icon(Icons.Outlined.SkipPrevious, "Previous sentence")
            }
            IconButton(onClick = { SpeechController.next(context) }, enabled = !state.preparing) {
                Icon(Icons.Outlined.SkipNext, "Next sentence")
            }
            TextButton(onClick = { SpeechController.stop(context) }) { Text("Stop narration") }
        }
        Text("Offline speech", style = MaterialTheme.typography.titleSmall)
        if (settingsOnly) Text("Choose a voice and speed. Open a book to listen.", style = MaterialTheme.typography.bodyMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("plapre4nano" to "Plapre 4 Nano", "plapre4" to "Plapre 4").forEach { (id,name) ->
                FilterChip(selected=settings.backend==id,onClick={
                    settings=settings.copy(backend=id);SpeechController.settings(context,settings)
                },label={Text("$name · Dansk")})
            }
            FilterChip(selected=settings.backend=="plapre3",onClick={
                settings=settings.copy(backend="plapre3");SpeechController.settings(context,settings)
            },label={Text("Plapre 3 · Dansk")})
            FilterChip(selected = settings.backend == "pico", onClick = {
                settings = settings.copy(backend = "pico"); SpeechController.settings(context, settings)
            }, label = { Text("Plapre Pico · Dansk") })
            FilterChip(selected = settings.backend == "kokoro", onClick = {
                settings = settings.copy(backend = "kokoro"); SpeechController.settings(context, settings)
            }, label = { Text("Kokoro · English") })
            FilterChip(selected = settings.backend == "supertonic", onClick = {
                settings = settings.copy(backend = "supertonic"); SpeechController.settings(context, settings)
            }, label = { Text("Supertonic 3") })
            FilterChip(selected = settings.backend == "android", onClick = {
                settings = settings.copy(backend = "android"); SpeechController.settings(context, settings)
            }, label = { Text("Android speech") })
        }
        if(settings.isLocal) {
            OutlinedButton(onClick={packsOpen=true}) { Icon(Icons.Outlined.Download,null);Text("Voice packs and samples") }
            if(!localReady)Text("Download this voice pack before starting local narration. You can hear a sample first.",style=MaterialTheme.typography.bodySmall)
        }
        if (settings.backend == "kokoro") Text("Kokoro speaks entirely on your device after its voice pack is installed. Model loading may take a little longer on the first start.",
            style = MaterialTheme.typography.bodySmall)
        if (settings.backend == "pico") Text("Experimental Danish narration, entirely on your device. Preparing the voice can take longer on first use. Higher playback speeds may need more buffering.", style = MaterialTheme.typography.bodySmall)
        if(settings.backend.isP4) Text(if(settings.backend=="plapre4") "Full Danish model. Prepare chapters ahead if live playback pauses." else "Freja and Søren · Danish AI narration. Test sustained words per minute below.",style=MaterialTheme.typography.bodySmall)
        if(settings.backend=="plapre3") Text("Experimental Danish narration with a larger FP32 model. Requires 64-bit Android. Loading and generation can take longer; prepare chapter audio ahead if playback catches up.",style=MaterialTheme.typography.bodySmall)
        if (settings.backend == "supertonic") {
            Text("Supertonic speaks English and Danish offline after its voice pack is installed.", style = MaterialTheme.typography.bodySmall)
            Text("Language", style = MaterialTheme.typography.titleSmall)
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                listOf("en" to "English", "da" to "Dansk").forEach { (code, label) ->
                    FilterChip(selected = settings.supertonicLanguage == code, onClick = {
                        settings = settings.copy(supertonicLanguage = code); SpeechController.settings(context, settings)
                    }, label = { Text(label) })
                }
            }
        }
        if (thisBook && state.preparing) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (thisBook && state.preparing) Text(state.preparation, style = MaterialTheme.typography.bodySmall)
        if(thisBook && state.preparationStage=="prepared") Text(state.preparation,style=MaterialTheme.typography.bodySmall)
        if(settings.isPlapre) {
            var advanced by remember { mutableStateOf(false) }
            TextButton(onClick={advanced=!advanced}) { Text(if(advanced) "Hide advanced settings" else "Advanced settings") }
            if(settings.backend.isP4) {
                val selectedBackend=settings.backend
                val prefs=context.getSharedPreferences("p4-performance",android.content.Context.MODE_PRIVATE)
                val fast=prefs.getInt("$selectedBackend-fast",0)
                val low=prefs.getInt("$selectedBackend-low",0)
                if(selectedBackend=="plapre4" && NpuSupport.supported){
                    val status by NpuSupport.status.collectAsStateWithLifecycle()
                    ChoiceRow("Acceleration",listOf("Automatic","CPU only"),if(settings.npuMode==0)"Automatic" else "CPU only"){choice->
                        settings=settings.copy(npuMode=if(choice=="Automatic")0 else 1)
                        SpeechController.settings(context,settings)
                    }
                    Text(if(settings.npuMode==1)"CPU only" else status.ifEmpty{"Qualcomm NPU · up to four passages. First use prepares 23 sections and caches about 556 MiB."},style=MaterialTheme.typography.bodySmall)
                }
                Text(if(NpuSupport.enabled(settings))"CPU fallback presets" else "CPU presets",style=MaterialTheme.typography.titleSmall)
                FlowRow(horizontalArrangement=Arrangement.spacedBy(6.dp)){
                    listOf("Automatic" to prefs.getInt("$selectedBackend-auto",fast),"Battery saver" to (if(low>0)low else 12),"Performance" to fast).forEach{(label,code)->
                        OutlinedButton(enabled=label!="Performance" || fast>0,onClick={
                            settings=settings.withThreads(code%10).let{if(selectedBackend=="plapre4")it.copy(fullWorkers=maxOf(1,code/10)) else it}
                            SpeechController.settings(context,settings)
                        }){Text(label)}
                    }
                }
                Text(if(fast==0)"Run a comparison to unlock measured settings. Automatic starts with one worker." else "Automatic favors fewer threads with playback headroom. Performance uses the fastest measured setting.",style=MaterialTheme.typography.bodySmall)
                val profiles=listOf("Auto","Fast start","Balanced","Extended","Custom")
                ChoiceRow("Buffer",profiles,profiles[settings.bufferProfile]) { name->
                    settings=settings.copy(bufferProfile=profiles.indexOf(name))
                    SpeechController.settings(context,settings)
                }
                if(settings.backend.isP4) {
                    Text("${settings.workers} worker(s) · ${settings.inferenceThreads.takeIf{it>0}?.toString()?:"Auto"} threads each")
                    if(settings.backend=="plapre4" && advanced && !state.playing && !state.preparing) {
                        ChoiceRow("Workers · up to 8 threads total",listOf("1","2","3","4"),"${settings.workers}") {
                            val n=it.toInt()
                            settings=settings.copy(fullWorkers=n,fullThreads=minOf(settings.fullThreads.takeIf{t->t>0}?:4,8/n))
                            SpeechController.settings(context,settings)
                        }
                    }
                }
            }
            if(advanced) Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically) {
                Text("CPU threads",Modifier.weight(1f))
                var threadMenu by remember { mutableStateOf(false) }
                Box {
                    TextButton(onClick={threadMenu=true}) { Text(if(settings.inferenceThreads==0) "Auto" else "${settings.inferenceThreads}") }
                    DropdownMenu(threadMenu,{threadMenu=false}) {
                        listOf(0,1,2,3,4,6,8).forEach { threads -> DropdownMenuItem(text={Text(if(threads==0) "Auto (up to 4)" else "$threads")},onClick={
                            settings=settings.withThreads(threads).let{if(it.backend=="plapre4")it.copy(fullWorkers=it.workers) else it}
                            SpeechController.settings(context,settings);threadMenu=false
                        }) }
                    }
                }
            }
            if(advanced) {
                if(state.playing || state.preparing) Text("Pause narration to change chunk and buffer settings.",style=MaterialTheme.typography.bodySmall)
                else {
                    ChoiceRow("Passage target (nearest sentence)",SpeechBufferConfiguration.words,if(settings.passageTargetWords==0)"Default" else "${settings.passageTargetWords}") {
                        settings=settings.copy(passageTargetWords=it.toIntOrNull() ?: 0);SpeechController.settings(context,settings)
                    }
                    ChoiceRow("Lookahead passages",SpeechBufferConfiguration.lookahead,"${settings.lookaheadPassages}") {
                        settings=settings.copy(lookaheadPassages=it.toInt());SpeechController.settings(context,settings)
                    }
                    if(!settings.backend.isP4 || settings.bufferProfile==4)ChoiceRow("Startup buffer (seconds)",SpeechBufferConfiguration.startup,"${settings.startBufferSeconds}") {
                        settings=settings.copy(startBufferSeconds=it.toInt());SpeechController.settings(context,settings)
                    }
                }
            }
            Row(Modifier.fillMaxWidth(),horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick={diagnosticsOpen=true},modifier=Modifier.weight(1f)) { Text(if(NpuSupport.enabled(settings))"CPU performance test" else "Performance test") }
                if(!settingsOnly) OutlinedButton(onClick={SpeechController.prepareChapter(context,bookId)},enabled=localReady && !state.preparing,modifier=Modifier.weight(1f)) { Text("Prepare chapter ahead") }
            }
        }
        if ((thisBook || state.previewing || settingsOnly) && state.error != null) Text(state.error!!, color = MaterialTheme.colorScheme.error)
        if (settings.backend == "android" && !probing && voices.isEmpty()) {
            Text("No installed offline English voice was found. Enable a speech engine and download English voice data in Android Speech settings.",
                style = MaterialTheme.typography.bodyMedium)
        }
        if (thisBook && state.passage.isNotBlank()) Text(state.passage.take(240), style = MaterialTheme.typography.bodySmall)
        Text("Voice", style = MaterialTheme.typography.titleSmall)
        Box {
            OutlinedButton(onClick = { voiceMenu = true }, enabled = settings.isLocal || voices.isNotEmpty()) {
                Text(if (settings.isLocal) localVoices.firstOrNull { it.name == settings.localVoice.toString() }?.label ?: "Choose a voice"
                    else voices.firstOrNull { it.name == settings.voice || (settings.voice.isBlank() && it.name == state.selectedVoice) }?.label
                    ?: if (probing) "Checking installed voices…" else "Best available English voice", maxLines = 2)
            }
            DropdownMenu(expanded = voiceMenu, onDismissRequest = { voiceMenu = false }) {
                if (settings.isLocal) localVoices.forEach { voice ->
                    DropdownMenuItem(text = { Text(voice.label) }, onClick = {
                        settings = if(settings.backend.isP4)settings.copy(p4Voice=voice.name.toInt())
                            else if(settings.backend=="plapre3")settings.copy(plapre3Voice=voice.name.toInt())
                            else if (settings.backend == "pico") settings.copy(picoVoice = voice.name.toInt())
                            else if (settings.backend == "supertonic") settings.copy(supertonicVoice = voice.name.toInt())
                            else settings.copy(aiVoice = voice.name.toInt())
                        SpeechController.settings(context, settings); voiceMenu = false
                    })
                } else voices.forEach { voice -> DropdownMenuItem(text = { Text(voice.label) }, onClick = {
                        settings = settings.copy(voice = voice.name); SpeechController.settings(context, settings); voiceMenu = false
                    }) }
            }
        }
        if(settings.isLocal){
            var custom by remember{mutableStateOf(false)}
            var value by remember{mutableStateOf("")}
            val choices=listOf("Natural","Multiplier")+SpeechPace.presets.map{"$it WPM"}+"Custom…"
            var expanded by remember{mutableStateOf(false)}
            val display=if(settings.useWpm)"${settings.targetWpm} WPM" else if(settings.rate==1f)"Natural" else "Multiplier"
            OutlinedButton(onClick={expanded=!expanded},modifier=Modifier.fillMaxWidth()){
                Text("Narration speed · $display"); Icon(Icons.Outlined.ArrowDropDown,null)
            }
            if(expanded)ChoiceRow("Choose a pace",choices,display){choice->
                expanded=false
                if(choice=="Custom…"){value=(settings.targetWpm.takeIf{it>0}?:300).toString();custom=true}
                else {
                    settings=when(choice){
                        "Natural"->settings.copy(targetWpm=0,rate=1f)
                        "Multiplier"->settings.copy(targetWpm=0)
                        else->settings.copy(targetWpm=choice.substringBefore(" ").toInt())
                    }
                    SpeechController.settings(context,settings)
                }
            }
            if(custom) AlertDialog(onDismissRequest={custom=false},title={Text("Custom narration speed")},
                text={OutlinedTextField(value,{value=it.filter(Char::isDigit).take(3)},label={Text("80–600 WPM")},singleLine=true,
                    keyboardOptions=androidx.compose.foundation.text.KeyboardOptions(keyboardType=androidx.compose.ui.text.input.KeyboardType.Number))},
                confirmButton={TextButton(enabled=(value.toIntOrNull()?:0) in 80..600,onClick={
                    settings=settings.copy(targetWpm=value.toInt());SpeechController.settings(context,settings);custom=false
                }){Text("Apply")}},dismissButton={TextButton(onClick={custom=false}){Text("Cancel")}})
        }
        if(settings.useWpm)Text("Target per passage · 0.5× to 3×. Pauses can lower the average.",style=MaterialTheme.typography.bodySmall)
        else {
        Text("Speed: ${String.format(Locale.ENGLISH, "%.2f", settings.rate)}×")
        Slider(value = settings.rate, onValueChange = { settings = settings.copy(rate = it) }, valueRange = .5f..3f, steps = 49,
            onValueChangeFinished = { SpeechController.settings(context, settings) })
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf(.75f, 1f, 1.25f, 1.5f, 1.75f, 2f, 2.5f, 3f).forEach { rate ->
                FilterChip(kotlin.math.abs(settings.rate - rate) < .01f, {
                    settings = settings.copy(rate = rate); SpeechController.settings(context, settings)
                }, label = { Text("${rate}×") })
            }
        }
        }
        OutlinedButton(onClick = {
            if(!localReady){packsOpen=true;return@OutlinedButton}
            app.voiceSamples.stop()
            if (state.previewing) SpeechController.cancelPreview(context) else SpeechController.preview(context, settings)
        }) { Text(if(!localReady)"Hear voice samples" else if (state.previewing) "Cancel voice preview" else "Preview voice") }
        if (state.previewing) {
            if (state.preparing) LinearProgressIndicator(Modifier.fillMaxWidth())
            Text(if (state.preparing) state.preparation else "Playing voice preview…", style = MaterialTheme.typography.bodySmall)
        }
        Text("Reader navigation", style = MaterialTheme.typography.titleSmall)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("line", "sentence", "paragraph").forEach { unit ->
                FilterChip(settings.navigationUnit == unit, {
                    settings = settings.copy(navigationUnit = unit); SpeechController.settings(context, settings)
                }, label = { Text(unit.replaceFirstChar { it.titlecase() }) })
            }
        }
        if(settings.backend.isP4) {
            val presets=NarrationPacing.presets
            val current=presets.entries.firstOrNull{it.value==listOf(settings.p4Sentence,settings.p4Paragraph,settings.p4Chapter)}?.key
            var custom by remember(settings.backend){mutableStateOf(current==null)}
            ChoiceRow("Narration pauses",presets.keys.toList()+"Custom",if(custom)"Custom" else current?:"Custom"){name->
                custom=name=="Custom"
                presets[name]?.let{v->
                    settings=settings.copy(p4Sentence=v[0],p4Paragraph=v[1],p4Chapter=v[2])
                    SpeechController.settings(context,settings)
                }
            }
            listOf("Sentence" to settings.p4Sentence,"Paragraph" to settings.p4Paragraph,"Chapter" to settings.p4Chapter).forEachIndexed{i,pair->
                if(custom){
                    Text("${pair.first} · ${pair.second} ms")
                    Slider(pair.second.toFloat(),{x->val n=(x/50).roundToInt()*50
                        settings=when(i){0->settings.copy(p4Sentence=n);1->settings.copy(p4Paragraph=n);else->settings.copy(p4Chapter=n)}
                    },valueRange=0f..5000f,steps=99,onValueChangeFinished={SpeechController.settings(context,settings)})
                }
            }
        } else {
        Text("Extra pauses", style = MaterialTheme.typography.titleSmall)
        Text("Between sentences · ${settings.sentencePauseMillis} ms", style = MaterialTheme.typography.bodySmall)
        Slider(settings.sentencePauseMillis.toFloat(), { settings = settings.copy(sentencePauseMillis = (it / 100).roundToInt() * 100) },
            valueRange = 0f..2000f, steps = 19, onValueChangeFinished = { SpeechController.settings(context, settings) })
        Text("Between paragraphs · ${settings.paragraphPauseMillis} ms", style = MaterialTheme.typography.bodySmall)
        Slider(settings.paragraphPauseMillis.toFloat(), { settings = settings.copy(paragraphPauseMillis = (it / 100).roundToInt() * 100) },
            valueRange = 0f..2000f, steps = 19, onValueChangeFinished = { SpeechController.settings(context, settings) })
        }
        if (thisBook && !settingsOnly) {
            Text("Sleep timer", style = MaterialTheme.typography.titleSmall)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(5, 15, 30, 60).forEach { minutes -> OutlinedButton(onClick = { SpeechController.sleep(context, minutes) }) { Text("$minutes min") } }
                OutlinedButton(onClick = { SpeechController.sleep(context, endChapter = true) }) { Text("End of ${state.chapterLabel.lowercase()}") }
                TextButton(onClick = { SpeechController.clearSleep(context) }) { Text("Off") }
            }
            if (state.sleepEndChapter) Text("Stops at the end of this ${state.chapterLabel.lowercase()}.", style = MaterialTheme.typography.bodySmall)
            state.sleepRemainingSeconds?.let { Text("${it / 60} min ${it % 60} sec remaining", style = MaterialTheme.typography.bodySmall) }
        }
        Text("Spoken passages are always highlighted and followed. Page navigation pauses listening and keeps its bookmark.", style = MaterialTheme.typography.bodySmall)
        TextButton(onClick = {
            val intent = Intent("com.android.settings.TTS_SETTINGS")
            runCatching { context.startActivity(intent) }.recoverCatching {
                context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }.onFailure { settingsError = "Android Speech settings could not be opened on this device." }
        }) { Text("Android Speech settings") }
        settingsError?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        state.recoveryNote?.let { Text(it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodySmall) }

    }
    if(packsOpen)VoicePacksPanel(initialBackend=settings.backend,close={packsOpen=false})
    if(diagnosticsOpen)PicoDiagnosticsPanel(backend=settings.backend,close={diagnosticsOpen=false;settings=SpeechSettings.load(context)})
}

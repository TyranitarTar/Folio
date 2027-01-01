package app.folio.reader

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.os.Process
import java.io.File
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import org.json.JSONArray
import org.json.JSONObject

internal data class PicoBenchmarkState(val running:Boolean=false,val message:String="",val report:String?=null,val backend:String="pico",val startedAt:Long=0L,val finishedAt:Long=0L,val completed:Int=0,val total:Int=0,val phase:String="Ready")

/** User-started foreground experiment. Fixed original text; never touches a book or its cache. */
internal object PicoBenchmarks {
    private val mutable=MutableStateFlow(PicoBenchmarkState())
    val state=mutable.asStateFlow()
    private val scope=CoroutineScope(SupervisorJob()+Dispatchers.Main.immediate)
    private var job:Job?=null
    private val execution=Mutex()
    @Volatile private var activeRun:Job?=null
    @Volatile private var engine:LocalSpeechEngine?=null
    suspend fun loadReport(context:Context,backend:String) {
        if(mutable.value.running)return
        val text=withContext(Dispatchers.IO) { File(context.filesDir,"diagnostics/$backend-benchmark.json").takeIf { it.isFile && it.length()<2_000_000 }?.readText() }
        if(text!=null && !mutable.value.running && runCatching { JSONObject(text).getJSONArray("trials") }.isSuccess)
            mutable.value=PicoBenchmarkState(message="Saved report from this device",report=text,backend=backend)
    }
    fun gpu(context:Context){
        if(job?.isActive==true || mutable.value.running || SpeechController.serviceRunning)return
        val app=context.applicationContext
        job=scope.launch{
            if(!execution.tryLock())return@launch
            mutable.value=PicoBenchmarkState(running=true,backend="plapre4",startedAt=android.os.SystemClock.elapsedRealtime(),phase="Loading / warm-up",message="Checking pack and comparing CPU with Vulkan…")
            try{
                val result=VulkanTrial.run(app,SpeechSettings.load(app).p4Voice)
                mutable.value=PicoBenchmarkState(backend="plapre4",message=result)
            }catch(e:CancellationException){mutable.value=PicoBenchmarkState(backend="plapre4",message="GPU trial cancelled.")}
            catch(e:Throwable){mutable.value=PicoBenchmarkState(backend="plapre4",message=e.message.orEmpty().take(250))}
            finally{execution.unlock()}
        }
    }
    fun cancel() { job?.cancel();activeRun?.cancel();engine?.cancelGeneration() }
    fun start(context:Context,backend:String="pico",wordTarget:Int=0,preload:Int=4,playbackRate:Float=1f,audible:Boolean=true,startupSeconds:Int=12,compareThreads:Boolean=false,extended:Boolean=false,durationMinutes:Int=0) {
        require(backend in setOf("pico","plapre3","plapre4nano","plapre4"))
        if(mutable.value.running || job?.isActive==true) return
        val app=context.applicationContext as FolioApp
        if(SpeechController.serviceRunning) { mutable.value=PicoBenchmarkState(message="Stop narration before benchmarking.");return }
        mutable.value=PicoBenchmarkState(running=true,message="Preparing ${SpeechSettings(backend=backend).engineLabel} benchmark…",backend=backend,startedAt=android.os.SystemClock.elapsedRealtime())
        job=scope.launch {
            val wake=app.getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"Folio:PicoBenchmark")
            try {
                wake.acquire(60*60*1000L)
                val settings=SpeechSettings.load(app).copy(backend=backend)
                val selectedThreads=settings.inferenceThreads.takeIf{it>0} ?: Runtime.getRuntime().availableProcessors().coerceIn(1,4)
                val result=run(app,counts=if(compareThreads && backend=="plapre4nano")listOf(1,2,3,4) else if(compareThreads)listOf(1,2,3,4,6,8) else listOf(selectedThreads),rounds=if(compareThreads)2 else 1,groups=compareThreads && !backend.isP4,extended=extended,durationMinutes=durationMinutes,startupSeconds=startupSeconds,progress={ mutable.value=mutable.value.copy(message=it) },backend=backend,wordTarget=wordTarget,preload=preload,playbackRate=playbackRate,audible=audible)
                mutable.value=mutable.value.copy(phase="Saving report")
                val report=result.toString()
                withContext(Dispatchers.IO) { val folder=File(app.filesDir,"diagnostics").apply{mkdirs()};File(folder,"$backend-benchmark.json").writeText(report) }
                mutable.value=mutable.value.copy(running=false,message="Benchmark complete.",report=report,backend=backend,finishedAt=android.os.SystemClock.elapsedRealtime(),phase="Complete")
            } catch(cancelled:CancellationException) { mutable.value=mutable.value.copy(running=false,message="Benchmark cancelled.");throw cancelled }
            catch(error:Throwable) { mutable.value=PicoBenchmarkState(message="Benchmark failed: ${error.message.orEmpty()}",backend=backend) }
            finally { if(wake.isHeld)wake.release();job=null }
        }
    }
    suspend fun run(context:Context, progress:(String)->Unit = {}, counts:List<Int> = listOf(1,2,3,4,6,8), rounds:Int=2, groups:Boolean=true,backend:String="pico",wordTarget:Int=0,preload:Int=4,playbackRate:Float=1f,audible:Boolean=false,startupSeconds:Int=12,extended:Boolean=false,durationMinutes:Int=0):JSONObject {
        require(backend in setOf("pico","plapre3","plapre4nano","plapre4"))
        check(execution.tryLock()) { "A speech benchmark is already running." }
        try {
            check(!SpeechController.serviceRunning) { "Stop narration before benchmarking." }
            activeRun=currentCoroutineContext()[Job]
            mutable.value=mutable.value.copy(running=true,backend=backend,report=null)
            return measure(context,progress={ mutable.value=mutable.value.copy(message=it);progress(it) },counts,rounds,groups,backend,wordTarget,preload,playbackRate,audible,startupSeconds,extended,durationMinutes)
        } finally {
            engine?.close();engine=null;activeRun=null
            mutable.value=mutable.value.copy(running=false,finishedAt=android.os.SystemClock.elapsedRealtime())
            execution.unlock()
        }
    }
    private suspend fun measure(context:Context, progress:(String)->Unit, counts:List<Int>, rounds:Int, groups:Boolean,backend:String,wordTarget:Int,preload:Int,playbackRate:Float,audible:Boolean,startupSeconds:Int,extended:Boolean,durationMinutes:Int):JSONObject {
        require(wordTarget in 0..35 && preload in 1..32 && playbackRate in .5f..3f && startupSeconds in 0..30)
        mutable.value=mutable.value.copy(startedAt=android.os.SystemClock.elapsedRealtime(),completed=0,total=rounds*counts.size+(if(groups)6 else 0)+1+(if(audible)1 else 0))
        require(counts.isNotEmpty() && counts.all{it in 1..8} && rounds in 1..3)
        val app=context.applicationContext
        val initialDevice=device(app)
        val trials=JSONArray()
        val parts=listOf("Hun åbner forsigtigt sin bog og finder sin gamle plads.","Udenfor skinner solen gennem vinduet mens katten sover ved døren.","På bordet står en kop te som stadig er varm.","Historien fortsætter i morgen igen.")
        val selected=SpeechSettings.load(app).copy(backend=backend,passageTargetWords=wordTarget,lookaheadPassages=preload,startBufferSeconds=startupSeconds)
        val prompts=SpeechBufferConfiguration.prompts(selected)
        val prompt=prompts.first()
        fun milestone(){mutable.value=mutable.value.copy(completed=mutable.value.completed+1)}
        val order=listOf(4,1,8,2,6).filter{it in counts}+counts.filter{it !in listOf(4,1,8,2,6)}
        val shared=if(backend.isP4)createLocalSpeechEngine(app,backend,4,onPreparation={progress(it)}).also{engine=it} else null
        val configs=when{
            backend=="plapre4" && counts.size>1->order.map{it to 1}+listOf(2 to 2,3 to 2,4 to 2,2 to 3,2 to 4)
            else->order.map{it to selected.workers}
        }
        mutable.value=mutable.value.copy(total=mutable.value.total+rounds*(configs.size-counts.size))
        for(round in 0 until rounds) for((threads,workers) in if(round%2==0)configs else configs.reversed()) {
            currentCoroutineContext().ensureActive()
            mutable.value=mutable.value.copy(phase="Loading / warm-up")
            progress("Round ${round+1}/$rounds · $workers × $threads threads · warming up")
            val local=shared?:createLocalSpeechEngine(app,backend,threads,onPreparation={progress(it)});engine=local
            try {
                val loading=System.nanoTime();local.prepare();val loadMs=(System.nanoTime()-loading)/1e6
                (local as? P4Engine)?.beginTrial()
                val cold=System.nanoTime();local.generate("Godmorgen. Hun åbner sin bog.",selected.withThreads(threads))
                val firstMs=(System.nanoTime()-cold)/1e6
                mutable.value=mutable.value.copy(phase="Generation")
                progress("Round ${round+1}/$rounds · measuring $workers × $threads threads")
                val cpu=Process.getElapsedCpuTime();val began=System.nanoTime()
                val clips=coroutineScope{List(workers){async{local.generate(prompt,selected.withThreads(threads).copy(fullWorkers=workers))}}.awaitAll()}
                val clip=clips.first()
                val frames=clips.sumOf{it.samples.size}
                val wall=(System.nanoTime()-began)/1e6;val cpuMs=Process.getElapsedCpuTime()-cpu
                val profile=(local as? PicoEngine)?.lastProfile
                trials.put(JSONObject().put("workers",workers).put("limited",(local as? P4Engine)?.limited==true).put("reason",(local as? P4Engine)?.limitReason.orEmpty()).put("activeWorkers",(local as? P4Engine)?.lastDecision?.workers?:workers).put("wpm",60000.0*workers*prompt.split(' ').size/wall).put("loadMs",loadMs).put("firstPassageMs",firstMs).put("round",round).put("threads",threads).put("wallMillis",wall)
                    .put("processCpuMillis",cpuMs).put("averageProcessCpuCores",cpuMs/wall)
                    .put("audioSeconds",frames.toDouble()/clip.sampleRate).put("rtf",wall*clip.sampleRate/frames/1000)
                    .apply { if(profile!=null) put("prefillMillis",profile[0]/1e6).put("decodeMillis",profile[1]/1e6).put("samplingMillis",profile[2]/1e6)
                    .put("kanadeMillis",profile[3]/1e6).put("hiftMillis",profile[4]/1e6).put("audioCodes",profile[6])
                    .put("nativeTotalMillis",profile[5]/1e6).put("audioCodesPerSecond",profile[6]*1e9/profile[5]) }
                    .put("audioDigest",clip.digest).put("words",prompt.split(' ').size).put("device",device(app)))
                milestone()
            } finally { if(local!==shared){local.close();engine=shared} }
        }
        val grouping=JSONArray()
        if(groups) {
            val local=shared?:createLocalSpeechEngine(app,backend,4,onPreparation={progress(it)});engine=local
            try {
                local.prepare();local.generate("Hun læser videre.",selected)
                for(number in 2..4) {
                    val texts=parts.take(number);val text=texts.joinToString(" ")
                    for(batch in listOf(false,true)) {
                        mutable.value=mutable.value.copy(phase="Passage grouping")
                        progress("Comparing ${text.split(' ').size} words · ${if(batch)"one group" else "separate sentences"}")
                        val began=System.nanoTime();var seconds=0.0
                        for(message in if(batch)listOf(text) else texts) {
                            val clip=local.generate(message,selected);seconds+=clip.samples.size.toDouble()/clip.sampleRate
                        }
                        grouping.put(JSONObject().put("words",text.split(' ').size).put("grouped",batch).put("wallMillis",(System.nanoTime()-began)/1e6).put("audioSeconds",seconds))
                        milestone()
                    }
                }
            } finally { if(local!==shared){local.close();engine=shared} }
        }
        mutable.value=mutable.value.copy(phase="Buffer simulation")
        progress("Measuring generation with $preload preloaded passages at ${playbackRate}× simulated playback")
        val measured=(0 until trials.length()).map { trials.getJSONObject(it) }
        val ranking=measured.groupBy{it.getInt("threads") to it.getInt("workers")}
        val eligible=ranking.filterValues{rows->rows.none{it.optBoolean("limited")}}
        val (best,workers)=eligible.ifEmpty{ranking}.maxBy{(_,rows)->rows.size/rows.sumOf{1.0/it.getDouble("wpm")}}.key
        val chosen=selected.withThreads(best).copy(fullWorkers=workers)
        if(shared!=null && counts.size>1 && eligible.isNotEmpty()){
            val sustainable=eligible.filterValues{rows->rows.all{it.getDouble("rtf")*playbackRate<0.85}}
            val low=sustainable.keys.minByOrNull{it.first*it.second}?: (minOf(2,best) to 1)
            val auto=eligible.filterValues{rows->rows.all{it.getDouble("rtf")*playbackRate<0.8}}.keys.minByOrNull{it.first*it.second}?: (best to workers)
            app.getSharedPreferences("p4-performance",Context.MODE_PRIVATE).edit()
                .putInt("$backend-auto",auto.second*10+auto.first).putInt("$backend-fast",workers*10+best).putInt("$backend-low",low.second*10+low.first).apply()
        }
        fun paced(clip:AiAudioClip,i:Int)=if(backend.isP4)NarrationPacing.pad(clip,if(i%6==5)chosen.p4Paragraph else chosen.p4Sentence,playbackRate) else clip
        fun words(count:Int)=(0 until count).sumOf{prompts[it%prompts.size].split(' ').size}
        val local=shared?:createLocalSpeechEngine(app,backend,best,onPreparation={progress(it)});engine=local
        val buffered=JSONArray();var stallSeconds=0.0;var stalls=0;var generationSeconds=0.0;var playEnd=0.0;var generatedAudio=0.0;var initialCount=0;var playbackStarted=false;var initialBufferedSeconds=0.0
        try {
            local.prepare()
            (local as? P4Engine)?.beginTrial()
            val batch=ArrayDeque<AiAudioClip>()
            var batchSeconds=0.0
            for(index in 0 until 12) {
                currentCoroutineContext().ensureActive()
                progress("Buffer simulation · passage ${index+1}/12")
                if(batch.isEmpty()){
                    val began=System.nanoTime()
                    batch.addAll(coroutineScope{List(minOf(workers,preload,12-index)){j->async{
                        paced(local.generate(prompts[(index+j)%prompts.size],chosen),index+j)
                    }}.awaitAll()})
                    batchSeconds=(System.nanoTime()-began)/1e9
                }
                val clip=batch.removeFirst()
                val compute=batchSeconds
                batchSeconds=0.0
                val duration=clip.samples.size.toDouble()/clip.sampleRate
                generationSeconds+=compute;generatedAudio+=duration
                buffered.put(JSONObject().put("computeSeconds",compute).put("audioSeconds",duration))
                if(!playbackStarted) {
                    initialCount++;initialBufferedSeconds+=duration;playEnd+=duration/playbackRate
                    if(initialCount>=minOf(preload,3) || initialBufferedSeconds/playbackRate>=startupSeconds) {playbackStarted=true;playEnd+=generationSeconds}
                } else {
                    val wait=(generationSeconds-playEnd).coerceAtLeast(0.0)
                    if(wait>0){stalls++;stallSeconds+=wait}
                    playEnd=maxOf(playEnd,generationSeconds)+duration/playbackRate
                }
            }
        } finally { if(local!==shared){local.close();engine=shared} }
        milestone()
        val buffer=JSONObject().put("reason",(local as? P4Engine)?.limitReason.orEmpty()).put("workers",workers).put("capacityWpm",words(12)*60/generationSeconds).put("pacedWpm",words(12)*60*playbackRate/generatedAudio).put("preloadedPassages",preload).put("initialPreloadedPassages",initialCount).put("startupBufferSeconds",startupSeconds).put("playbackRate",playbackRate.toDouble()).put("requestedWords",wordTarget)
            .put("actualWords",prompt.split(' ').size).put("threads",best).put("generationSeconds",generationSeconds).put("audioSeconds",generatedAudio)
            .put("simulatedStalls",stalls).put("simulatedStallSeconds",stallSeconds).put("passages",buffered)
            .put("method","Real batched generation; modeled audio consumption after preloading. No physical playback, Bluetooth or real queue stall measurement.")
        val samples=JSONArray()
        val live=if(audible) {
            mutable.value=mutable.value.copy(phase="Live audio playback")
            val audio=app.getSystemService(android.media.AudioManager::class.java)
            val focus=android.media.AudioFocusRequest.Builder(android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_MEDIA).setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setOnAudioFocusChangeListener { change->if(change<0)cancel() }.build()
            check(audio.requestAudioFocus(focus)==android.media.AudioManager.AUDIOFOCUS_REQUEST_GRANTED){"Audio focus is unavailable; stop other playback and retry."}
            val playbackEngine=shared?:createLocalSpeechEngine(app,backend,best,onPreparation={progress(it)});engine=playbackEngine
            try {
                playbackEngine.prepare()
                (playbackEngine as? P4Engine)?.beginTrial()
                LiveSpeechBenchmark.run(preload,if(durationMinutes>0)10000 else if(extended)60 else 12,playbackRate,progress,startupSeconds,workers,durationMinutes) {index->
                    if(index%(if(durationMinutes>0)25 else 5)==0)synchronized(samples){samples.put(device(app).put("passage",index+1).put("activeWorkers",(playbackEngine as? P4Engine)?.lastDecision?.workers?:workers).put("pressure",(playbackEngine as? P4Engine)?.lastDecision?.reason.orEmpty()))}
                    paced(playbackEngine.generate(prompts[index%prompts.size],chosen),index)
                }.apply{
                    val timeline=getJSONArray("passages")
                    var previous=0.0
                    var wordCount=0
                    val pace=JSONArray()
                    for(i in 0 until timeline.length()){
                        wordCount+=prompts[i%prompts.size].split(' ').size
                        if(i%5==4 || i==timeline.length()-1){
                            val t=timeline.getJSONObject(i).getDouble("playedAtSeconds")
                            if(t>previous)pace.put(wordCount*60/(t-previous))
                            previous=t
                            wordCount=0
                        }
                    }
                    put("pace",pace)
                    put("deliveredWpm",words(getInt("playedCount"))*60/getDouble("playbackWallSeconds"))
                    put("limited",(playbackEngine as? P4Engine)?.limited==true)
                    put("reason",(playbackEngine as? P4Engine)?.limitReason.orEmpty())
                }
            } finally {playbackEngine.close();engine=null;audio.abandonAudioFocusRequest(focus)}
        } else null
        if(audible)milestone()
        return JSONObject().put("deviceSamples",samples).put("workers",workers).put("schema",3).put("appVersion",app.packageManager.getPackageInfo(app.packageName,0).versionName).put("backend",backend).put("initialDevice",initialDevice).put("device",device(app)).put("trials",trials).put("grouping",grouping).put("bufferSimulation",buffer).put("livePlayback",live ?: JSONObject.NULL).put("requestedWords",wordTarget).put("startupBufferSeconds",startupSeconds).put("actualWordCounts",JSONArray(prompts.map{it.split(' ').size})).put("voice",selected.localVoice)
            .put("notes","Warmup and model loading excluded. CPU cores is process CPU time / wall time, including UI work; not per-model exclusive. Source playback rate is 1x. No listening cursor or voice preference changed.")
    }
    private fun device(context:Context):JSONObject {
        val info=ActivityManager.MemoryInfo();context.getSystemService(ActivityManager::class.java).getMemoryInfo(info)
        val power=context.getSystemService(PowerManager::class.java)
        val battery=context.registerReceiver(null,IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        return JSONObject().put("model",Build.MODEL).put("manufacturer",Build.MANUFACTURER).put("android",Build.VERSION.SDK_INT)
            .put("reportedCpuCores",Runtime.getRuntime().availableProcessors()).put("abi",Build.SUPPORTED_ABIS.firstOrNull().orEmpty())
            .put("availableMemoryMiB",info.availMem/1048576).put("totalMemoryMiB",info.totalMem/1048576)
            .put("processPssMiB",Debug.getPss()/1024.0)
            .put("batteryPercent",battery?.getIntExtra("level",-1)?:-1)
            .put("batteryTemperatureC",(battery?.getIntExtra("temperature",0) ?: 0)/10.0)
            .put("thermalStatus",if(Build.VERSION.SDK_INT>=29)power.currentThermalStatus else -1)
    }
}

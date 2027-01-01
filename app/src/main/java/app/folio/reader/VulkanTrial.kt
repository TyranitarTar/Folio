package app.folio.reader

import android.app.Service
import android.content.*
import android.os.*
import kotlinx.coroutines.*
import kotlin.coroutines.resume

/** One-shot diagnostic in a private process. A faulty driver cannot take the reader down. */
class VulkanTrialService:Service(){
    private var started=false
    private val listener=Messenger(Handler(Looper.getMainLooper()){m->
        if(!started && m.replyTo!=null){
            started=true
            val reply=m.replyTo
            val voice=m.arg1.coerceIn(0,1)
            Thread({
                val result=runCatching{measure(voice)}.getOrElse{"GPU test unavailable · "+it.message.orEmpty().take(200)}
                runCatching{reply.send(Message.obtain().apply{data=Bundle().apply{putString("result",result)}})}
            },"Folio Vulkan trial").start()
        }
        true
    })
    override fun onBind(intent:Intent)=listener.binder
    override fun onDestroy(){
        super.onDestroy()
        // Only this non-exported, dedicated service lives in :folio_gpu.
        if(Build.VERSION.SDK_INT>=28 && android.app.Application.getProcessName()==packageName+":folio_gpu")
            android.os.Process.killProcess(android.os.Process.myPid())
    }
    private fun measure(voice:Int):String {
        val pack=VoicePackCatalog.load(this).single{it.backend=="plapre4"}
        val folder=java.io.File(noBackupFilesDir,"local-voices/"+pack.version)
        val lines=listOf("Hun læser videre.","Hun åbner forsigtigt sin bog og finder sin gamle plads.","Udenfor skinner solen gennem vinduet mens katten sover ved døren.")
        fun runBackend(threads:Int):Pair<Double,Double>{
            val mem=android.app.ActivityManager.MemoryInfo()
            getSystemService(android.app.ActivityManager::class.java).getMemoryInfo(mem)
            check(!mem.lowMemory && mem.availMem>mem.threshold+2200L*1048576){"Insufficient free memory for the trial."}
            val id=P4Native.open(folder.absolutePath,false,threads)
            try{
                var nanos=0L
                var samples=0
                for((i,text) in lines.withIndex()){
                    if(Build.VERSION.SDK_INT>=29)check(getSystemService(PowerManager::class.java).currentThermalStatus<3){"Phone is too hot."}
                    val t=System.nanoTime()
                    val pcm=P4Native.generate(id,voice,DanishP4.normalize(text),0,maxOf(1,threads))
                    val elapsed=System.nanoTime()-t
                    SpeechPcm.validate(pcm,24000,normalize=false)
                    check(pcm.size in 6000..480000){"Unexpected audio length."}
                    if(i>0){nanos+=elapsed;samples+=pcm.size}
                }
                return lines.drop(1).sumOf{it.split(' ').size}*60e9/nanos to samples/24000.0
            }finally{P4Native.close(id)}
        }
        val cpu=runBackend(4)
        val gpu=runBackend(0)
        return "CPU (1 × 4) %.0f WPM · Vulkan %.0f WPM\nAudio %.1f s CPU · %.1f s GPU\nTwo timed passages after warm-up. CPU playback unchanged.".format(cpu.first,gpu.first,cpu.second,gpu.second)
    }
}

internal object VulkanTrial{
    suspend fun run(context:Context,voice:Int):String {
        val app=context.applicationContext
        val pack=VoicePackCatalog.load(app).single{it.backend=="plapre4"}
        VoiceModelUse.acquire(app,pack.version).use{
            VerifiedSpeechAssets.prepare(app,pack.backend,pack.version,pack.files,{false})
            return withTimeoutOrNull(180000L){
                val result=CompletableDeferred<String>()
                val listener=Messenger(Handler(Looper.getMainLooper()){m->
                    result.complete(m.data.getString("result")?:"GPU trial failed")
                    true
                })
                val connection=object:ServiceConnection{
                    override fun onServiceConnected(name:ComponentName,binder:IBinder){
                        runCatching{Messenger(binder).send(Message.obtain().apply{replyTo=listener;arg1=voice})}
                            .onFailure{result.complete("GPU trial could not start")}
                    }
                    override fun onServiceDisconnected(name:ComponentName){result.complete("GPU process stopped. CPU playback unchanged.")}
                    override fun onBindingDied(name:ComponentName){onServiceDisconnected(name)}
                    override fun onNullBinding(name:ComponentName){onServiceDisconnected(name)}
                }
                check(app.bindService(Intent(app,VulkanTrialService::class.java),connection,Context.BIND_AUTO_CREATE)){"Cannot start the GPU trial"}
                try{result.await()}finally{app.unbindService(connection)}
            }?:"GPU test timed out. CPU playback unchanged."
        }
    }
}

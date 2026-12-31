package app.folio.reader

import android.content.Context
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine

internal val String.isP4 get() = this == "plapre4nano" || this == "plapre4"
internal object P4Native {
    init { System.loadLibrary("folio_p4") }
    external fun open(folder:String, nano:Boolean, threads:Int):Long
    external fun generate(id:Long, voice:Int, text:String):FloatArray
    external fun stop(id:Long, stopped:Boolean)
    external fun close(id:Long)
}

internal class P4Engine(context: Context, override val backend:String, requested:Int,
                       private val progress:(String)->Unit = {}):LocalSpeechEngine {
    val threads=if(requested==0) Runtime.getRuntime().availableProcessors().coerceIn(1,4) else requested.also{require(it in 1..8)}
    private val app=context.applicationContext
    private val pack=VoicePackCatalog.load(app).single { it.backend==backend && backend.isP4 }
    private val closed=AtomicBoolean()
    private val generation=AtomicLong()
    private var lease:java.io.Closeable?=null
    @Volatile private var handle=0L
    override val prepared get()=handle!=0L && !closed.get()
    override suspend fun prepare(){
        if(prepared)return
        check(android.os.Process.is64Bit()){"Plapre 4 needs a 64-bit Android device."}
        synchronized(this) {
            check(!closed.get())
            if(lease==null)lease=VoiceModelUse.acquire(app,pack.version)
        }
        progress("Checking "+pack.label+"…")
        val dir=VerifiedSpeechAssets.prepare(app,backend,pack.version,pack.files,closed::get)
        worker {
            if(handle==0L){
                progress("Loading "+pack.label+"…")
                handle=P4Native.open(dir.absolutePath,backend=="plapre4nano",threads)
                check(handle!=0L)
                progress("Preparing first passage…")
            }
        }
    }
    private suspend fun <T> worker(block:()->T):T=suspendCancellableCoroutine { c ->
        c.invokeOnCancellation { cancelGeneration() }
        LocalVoiceWorker.executor.execute {
            if(!c.isActive)return@execute
            try {
                check(!closed.get())
                val result=block()
                if(c.isActive)c.resume(result)
            }catch(t:Throwable){if(c.isActive)c.resumeWithException(t)}
        }
    }
    override suspend fun generate(text:String,settings:SpeechSettings):AiAudioClip {
        require(settings.backend==backend && settings.localVoice in 0..1)
        require(text.isNotBlank() && text.length<=400)
        val token=generation.get()
        prepare()
        currentCoroutineContext().ensureActive()
        return worker {
            P4Native.stop(handle,false)
            if(token!=generation.get())throw CancellationException()
            val started=System.nanoTime()
            val raw=try{P4Native.generate(handle,settings.localVoice,DanishP4.normalize(text))}
                catch(e:Exception){if(token!=generation.get())throw CancellationException() else throw e}
            if(token!=generation.get())throw CancellationException()
            SpeechPcm.validate(raw,24000,normalize=false)
            val pcm=PicoPadding.trim(raw,24000).samples
            SpeechPcm.validate(pcm,24000,normalize=false)
            AiAudioClip(pcm,24000,(System.nanoTime()-started)/1_000_000,SpeechPcm.digest(pcm,24000))
        }
    }
    override fun cancelGeneration(){
        generation.incrementAndGet()
        handle.takeIf{it!=0L}?.let{P4Native.stop(it,true)}
    }
    override fun close(){
        if(!closed.compareAndSet(false,true))return
        cancelGeneration()
        LocalVoiceWorker.executor.execute {
            try{val id=handle;handle=0L;if(id!=0L)P4Native.close(id)}
            finally{synchronized(this){lease?.close();lease=null}}
        }
    }
}

internal object DanishP4 {
    private val months="januar februar marts april maj juni juli august september oktober november december".split(' ')
    private val days="første anden tredje fjerde femte sjette syvende ottende niende tiende ellevte tolvte trettende fjortende femtende sekstende syttende attende nittende tyvende enogtyvende toogtyvende treogtyvende fireogtyvende femogtyvende seksogtyvende syvogtyvende otteogtyvende niogtyvende tredivte enogtredivte".split(' ')
    private val dates=Regex("""\b(0?[1-9]|[12]\d|3[01])([./-])(0?[1-9]|1[0-2])\2(\d{4})\b""")
    private val times=Regex("""(?i)\b(?:kl\.?\s*(\d{1,2})[.:]|(\d{1,2}):)([0-5]\d)\b""")
    private val abbreviations=mapOf("f.eks." to "for eksempel","bl.a." to "blandt andet","dvs." to "det vil sige","kr." to "kroner","kl." to "klokken","ca." to "cirka","osv." to "og så videre")
    fun normalize(input:String):String {
        var s=dates.replace(input){ val g=it.groupValues; days[g[1].toInt()-1]+" "+months[g[3].toInt()-1]+" "+g[4] }
        s=times.replace(s){val g=it.groupValues;val m=g[3].toInt()
            "klokken "+(g[1]+g[2]).toInt()+when{m==0->"";m<10->" nul "+m;else->" "+m}}
        for((short,long) in abbreviations)s=Regex("(?i)\\b"+Regex.escape(short)+"(?=\\s|$)").replace(s,long)
        return PicoEngine.normalize(s.replace(Regex("""(?<=\d)%(?!\p{L})""")," procent"))
    }
}

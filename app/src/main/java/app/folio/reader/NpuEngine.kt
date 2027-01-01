package app.folio.reader

import android.content.*
import android.os.*
import java.nio.ByteOrder
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.flow.MutableStateFlow

internal object NpuSupport {
    val supported get()=Build.VERSION.SDK_INT>=31 && Build.MODEL.startsWith("SM-S948") &&
        Build.SOC_MODEL.startsWith("SM8850") && android.os.Process.is64Bit()
    val status=MutableStateFlow("")
    fun enabled(s:SpeechSettings)=s.backend=="plapre4" && s.npuMode==0 && supported
    fun size(c:Context)=NpuGraphs.size(c)
    fun clear(c:Context)=NpuGraphs.clear(c)
}

/** A single request at a time, with up to four independently checkpointed passages. */
@androidx.annotation.RequiresApi(31)
internal class NpuEngine(private val app:Context,val threads:Int,private val progress:(String)->Unit):LocalSpeechEngine {
    override val backend="plapre4"
    private val pack=VoicePackCatalog.load(app).single{it.backend==backend}
    private val scope=CoroutineScope(SupervisorJob()+Dispatchers.IO)
    private val lock=Mutex()
    private var lease:java.io.Closeable?=null
    private var connected=CompletableDeferred<Messenger>()
    private var bound=false
    @Volatile private var sequence=0
    @Volatile private var closed=false
    @Volatile private var cpu:P4Engine?=null
    @Volatile private var ready=false
    override val prepared get()=ready && !closed
    private data class Work(val text:String,val s:SpeechSettings,val result:CompletableDeferred<AiAudioClip>)
    private val jobs=Channel<Work>(Channel.UNLIMITED)
    @Volatile private var waiting:CompletableDeferred<Bundle>?=null
    private val connection=object:ServiceConnection{
        override fun onServiceConnected(name:ComponentName,binder:IBinder){connected.complete(Messenger(binder))}
        override fun onServiceDisconnected(name:ComponentName){
            val e=IllegalStateException("accelerator disconnected")
            connected.completeExceptionally(e); waiting?.completeExceptionally(e)
        }
        override fun onBindingDied(name:ComponentName)=onServiceDisconnected(name)
        override fun onNullBinding(name:ComponentName)=onServiceDisconnected(name)
    }
    private val listener=Messenger(Handler(Looper.getMainLooper()){m->
        val data=m.data
        if(m.arg1!=sequence || waiting?.isActive!=true){
            if(m.what==3)androidx.core.os.BundleCompat.getParcelable(data,"pcm",SharedMemory::class.java)?.close()
        }else when(m.what){
            2->progress(data.getString("stage").orEmpty())
            4->waiting?.completeExceptionally(IllegalStateException(data.getString("reason")?:"accelerator error"))
            else->waiting?.complete(data)
        }
        true
    })
    private suspend fun call(op:Int,b:Bundle):Bundle {
        val result=CompletableDeferred<Bundle>()
        sequence++;waiting=result
        try{
            return withTimeoutOrNull(120000L){
                connected.await().send(Message.obtain().apply{what=op;arg1=sequence;replyTo=listener;data=b})
                result.await()
            }?:error("accelerator timeout")
        }finally{waiting=null;result.cancel()}
    }
    private fun release(){
        if(bound){bound=false;runCatching{app.unbindService(connection)};connected=CompletableDeferred()}
        lease?.close();lease=null
    }
    private suspend fun fallback(t:Throwable){
        currentCoroutineContext().ensureActive()
        check(!closed)
        release()
        NpuSupport.status.value="CPU fallback · "+(t.message?:"NPU unavailable").take(110)
        progress("Using CPU for this session…")
        cpu=P4Engine(app,backend,threads,progress)
        cpu!!.prepare()
    }
    override suspend fun prepare() {
        if(prepared)return
        withContext(Dispatchers.IO){
            lock.withLock{
                if(prepared)return@withLock
                check(!closed)
                if(cpu!=null)cpu!!.prepare() else {
                    if(lease==null)lease=VoiceModelUse.acquire(app,pack.version)
                    progress("Checking Plapre 4…")
                    VerifiedSpeechAssets.prepare(app,backend,pack.version,pack.files,{closed})
                    try{
                        if(!bound){
                            bound=app.bindService(Intent(app,NpuService::class.java),connection,Context.BIND_AUTO_CREATE)
                            check(bound){"cannot start accelerator"}
                        }
                        val info=call(1,Bundle().apply{putString("version",pack.version)})
                        NpuSupport.status.value="NPU ready · "+info.getInt("hits")+"/23 sections reused"
                    }catch(t:Throwable){
                        if(t is CancellationException){release();throw t}
                        fallback(t)
                    }
                }
                ready=true
            }
        }
    }
    private suspend fun render(batch:List<Work>){
        val start=System.nanoTime()
        if(cpu==null){
            try{
                val data=call(2,Bundle().apply{
                    putStringArray("lines",batch.map{DanishP4.normalize(it.text)}.toTypedArray())
                    putIntArray("voices",batch.map{it.s.localVoice}.toIntArray())
                })
                val clips=checkNotNull(androidx.core.os.BundleCompat.getParcelable(data,"pcm",SharedMemory::class.java)).use{mem->
                    val sizes=checkNotNull(data.getIntArray("counts"))
                    check(sizes.size==batch.size)
                    val buf=mem.mapReadOnly()
                    try{
                        val pcm=buf.order(ByteOrder.nativeOrder()).asFloatBuffer()
                        sizes.map{size->
                            SpeechPcm.checkSize(24000,size)
                            val raw=FloatArray(size);pcm.get(raw)
                            SpeechPcm.validate(raw,24000,false)
                            val samples=PicoPadding.trim(raw,24000).samples
                            SpeechPcm.validate(samples,24000,false)
                            AiAudioClip(samples,24000,(System.nanoTime()-start)/1000000/batch.size,SpeechPcm.digest(samples,24000))
                        }
                    }finally{SharedMemory.unmap(buf)}
                }
                NpuSupport.status.value="Qualcomm NPU · 23 sections · "+batch.size+" passage(s) in last batch"
                batch.forEachIndexed{i,w->w.result.complete(clips[i])}
                return
            }catch(t:Throwable){fallback(t)}
        }
        for(w in batch)if(w.result.isActive)w.result.complete(cpu!!.generate(w.text,w.s))
    }
    init{
        scope.launch{
            for(first in jobs){
                val batch=mutableListOf(first)
                try{
                    delay(32)
                    while(batch.size<4)batch.add(jobs.tryReceive().getOrNull()?:break)
                    val active=batch.filter{it.result.isActive}
                    if(active.isNotEmpty())lock.withLock{render(active)}
                }catch(t:Throwable){batch.forEach{it.result.completeExceptionally(t)}}
            }
        }
    }
    override suspend fun generate(text:String,settings:SpeechSettings):AiAudioClip{
        require(text.isNotBlank()&&text.length<=400)
        prepare()
        val out=CompletableDeferred<AiAudioClip>()
        try{jobs.send(Work(text,settings,out));return out.await()}finally{out.cancel()}
    }
    override fun cancelGeneration(){cpu?.cancelGeneration()}
    override fun close(){
        closed=true;jobs.close();waiting?.cancel()
        scope.cancel()
        while(true){val w=jobs.tryReceive().getOrNull()?:break;w.result.cancel()}
        CoroutineScope(Dispatchers.IO).launch{lock.withLock{release();cpu?.close()}}
    }
}

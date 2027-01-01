package app.folio.reader

import android.app.*
import android.content.*
import android.os.*
import java.io.File
import java.nio.ByteOrder
import java.util.concurrent.Executors
import androidx.annotation.RequiresApi

/** Driver and QNN memory live only in :folio_npu. The parent owns the model lease. */
class NpuService:Service(){
    private external fun enable(n:Int):Int
    private val serial=Executors.newSingleThreadExecutor()
    private val workers=Executors.newFixedThreadPool(4)
    private var handle=0L
    private lateinit var graphs:NpuGraphs
    @JvmField internal var pack:NpuPack?=null
    @Volatile private var group:NpuBatch?=null
    private lateinit var reply:Messenger
    private var request=0
    private fun send(kind:Int,data:Bundle=Bundle()) {
        reply.send(Message.obtain().apply{what=kind;arg1=request;this.data=data})
    }
    fun progress(s:String){send(2,Bundle().apply{putString("stage",s)})}
    fun line(s:String)=progress(s)
    fun check(reserve:Int){
        val m=ActivityManager.MemoryInfo()
        getSystemService(ActivityManager::class.java).getMemoryInfo(m)
        check(!m.lowMemory && m.availMem>m.threshold+reserve*1048576L){"memory pressure"}
        if(Build.VERSION.SDK_INT<31)throw IllegalStateException("Requires Android 12")
        check(getSystemService(PowerManager::class.java).currentThermalStatus<3){"phone too warm"}
    }
    fun span(i:Int,x:FloatArray,r:FloatArray,out:FloatArray)=group?.submit(i,x,r,out)?:false
    private fun prepare(version:String){
        check(VoiceModelUse.validVersion(version))
        check(2200)
        val folder=File(noBackupFilesDir,"local-voices/$version")
        pack=NpuPack(this,folder)
        progress("Loading Plapre 4…")
        handle=P4Native.open(folder.absolutePath,false,2)
        check(handle!=0L)
        graphs=NpuGraphs(this,4)
        try{graphs.setup(23,true)}catch(e:Exception){
            check(800)
            graphs.close()
            NpuGraphs.clear(this)
            progress("Rebuilding NPU sections without cache…")
            graphs=NpuGraphs(this,4)
            graphs.setup(23,false)
        }
        check(enable(23)==23)
        send(1,Bundle().apply{putInt("hits",graphs.hits)})
    }
    @RequiresApi(31)
    private fun generate(data:Bundle){
        check(450)
        val lines=checkNotNull(data.getStringArray("lines"))
        val voices=checkNotNull(data.getIntArray("voices"))
        require(lines.size in 1..4 && lines.size==voices.size)
        val batch=NpuBatch(lines.size,graphs)
        group=batch
        val before=graphs.calls
        val jobs=lines.mapIndexed{i,text->workers.submit<FloatArray>{
            try{ P4Native.generate(handle,voices[i],text,i,2) }
            catch(t:Throwable){batch.abort(t.message?:"generation failed");throw t}
            finally{batch.done()}
        }}
        val clips=jobs.map{it.get()}
        check(graphs.calls>before)
        val counts=clips.map{SpeechPcm.checkSize(24000,it.size);it.size}.toIntArray()
        SharedMemory.create("Folio speech",counts.sum()*4).use{mem->
            val buf=mem.mapReadWrite()
            try{val floats=buf.order(ByteOrder.nativeOrder()).asFloatBuffer();clips.forEach{floats.put(it)}}
            finally{SharedMemory.unmap(buf)}
            send(3,Bundle().apply{putParcelable("pcm",mem);putIntArray("counts",counts)})
        }
    }
    private val inbox=Messenger(Handler(Looper.getMainLooper()){m->
        val op=m.what;val id=m.arg1;val target=m.replyTo;val data=m.data
        serial.execute{
            request=id;reply=target
            try{if(Build.VERSION.SDK_INT<31)throw IllegalStateException("Requires Android 12");if(op==1)prepare(checkNotNull(data.getString("version")))else generate(data)}
            catch(t:Throwable){runCatching{send(4,Bundle().apply{putString("reason",t.message?.take(130))})}}
        }
        true
    })
    override fun onBind(intent:Intent)=inbox.binder
    override fun onDestroy(){
        super.onDestroy()
        if(Build.VERSION.SDK_INT>=28 && Application.getProcessName()==packageName+":folio_npu")android.os.Process.killProcess(android.os.Process.myPid())
    }
}



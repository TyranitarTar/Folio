package app.folio.reader
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlinx.coroutines.*
import java.io.File
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class P4InstrumentedTest {
    @Test fun offline()=runBlocking<Unit>{
        val app=InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as FolioApp
        check(app.packageName.endsWith(".debug"))
        val id=InstrumentationRegistry.getArguments().getString("pack")!!
        require(id.isP4)
        val store=app.voicePacks
        store.existingCheck.join()
        val pack=store.pack(id)
        val archive=File(app.filesDir,"test-p4.zip")
        if(archive.isFile) {
            assertEquals(pack.sha256,store.hash(archive))
            store.install(pack,archive){_,_->}
        }
        check(store.verify(store.directory(pack),pack))
        if(InstrumentationRegistry.getArguments().getString("gpu")=="yes"){
            val result=VulkanTrial.run(app,0)
            android.util.Log.i("P4Test","Vulkan trial: "+result)
            check(result.isNotBlank())
            return@runBlocking
        }
        val seen=mutableSetOf<String>()
        val settings=SpeechSettings(backend=id,rate=2f)
        for(threads in listOf(2,4)){
            val engine=createLocalSpeechEngine(app,id,threads)
            try{
                engine.prepare()
                val voice=if(threads==2)0 else 1
                val clip=engine.generate("Hun læser videre.",settings.copy(p4Voice=voice))
                assertEquals(24000,clip.sampleRate)
                assertTrue(clip.samples.size in 6000..240000)
                if(id=="plapre4" && threads==2) {
                    val results=coroutineScope{listOf("Nu er det morgen.","Han går hjem igen.","Her er min bog.","God aften.").map{line->async{engine.generate(line,settings.copy(fullWorkers=4,fullThreads=2))}}.awaitAll()}
                    assertEquals(4,results.map{it.digest}.distinct().size)
                    assertTrue(results.all{it.samples.size>6000})
                    android.util.Log.i("P4Test","Four passages finished, limited="+(engine as P4Engine).limited)
                }
                if(id=="plapre4nano" && threads==2) {
                    val short=engine.generate("Hun læser videre.",settings.copy(nanoThreads=1))
                    val fast=engine.generate("Hun læser videre.",settings.copy(nanoThreads=4))
                    assertTrue(short.samples.size>6000 && fast.samples.size>6000)
                }
                seen.add(clip.digest!!)
                android.util.Log.i("P4Test","$id $threads threads: "+clip.samples.size+" frames")
                val job=launch { engine.generate("Solen går ned over havet, mens hun sidder og læser sin bog.",settings) }
                delay(120)
                job.cancelAndJoin()
                assertTrue(job.isCancelled)
            }finally{engine.close()}
        }
        assertEquals(2,seen.size)
        if(id=="plapre4nano" && InstrumentationRegistry.getArguments().getString("live")=="yes") {
            val report=PicoBenchmarks.run(app,counts=listOf(1,2),rounds=1,groups=false,backend=id,preload=4,playbackRate=2f,audible=true,startupSeconds=2)
            val actual=report.getJSONObject("livePlayback")
            assertEquals(12,actual.getInt("playedCount"))
            assertTrue(actual.getDouble("deliveredWpm")>0)
            android.util.Log.i("P4Test","Live WPM="+actual.getDouble("deliveredWpm")+" waits="+actual.getInt("queueWaits"))
        }
    }
}

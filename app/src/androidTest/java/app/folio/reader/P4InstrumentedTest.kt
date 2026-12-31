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
                seen.add(clip.digest!!)
                android.util.Log.i("P4Test","$id $threads threads: "+clip.samples.size+" frames")
                val job=launch { engine.generate("Solen går ned over havet, mens hun sidder og læser sin bog.",settings) }
                delay(120)
                job.cancelAndJoin()
                assertTrue(job.isCancelled)
            }finally{engine.close()}
        }
        assertEquals(2,seen.size)
    }
}

package app.folio.reader
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[35])
class P4Test {
    @Test fun packsAndSettings(){
        val app=ApplicationProvider.getApplicationContext<FolioApp>()
        val packs=VoicePackCatalog.load(app).filter{it.backend.isP4}
        assertEquals(2,packs.size)
        val keys=mutableSetOf<String>()
        var s=SpeechSettings(rate=2f,backend="plapre4nano").withThreads(3)
        s=s.copy(backend="plapre4").withThreads(6)
        for(p in packs){
            assertEquals(listOf("Freja","Søren"),p.voices.map{it.label})
            assertTrue(p.voices.all{it.sample!=null})
            for(v in 0..1){
                val chosen=s.copy(backend=p.backend,p4Voice=v)
                chosen.save(app)
                assertEquals(chosen,SpeechSettings.load(app))
                assertEquals(if(p.backend=="plapre4")6 else 3,chosen.inferenceThreads)
                assertTrue(chosen.isLocal && chosen.isPlapre)
                assertEquals(2f,chosen.playbackRate,0f)
                assertEquals(chosen.audioKey("Hej"),chosen.copy(rate=1f).audioKey("Hej"))
                keys.add(chosen.audioKey("Hej"))
            }
        }
        assertEquals(4,keys.size)
    }
    @Test fun danish(){
        assertEquals("klokken fjorten tredive.",DanishP4.normalize("kl. 14.30"))
        assertTrue(DanishP4.normalize("Den 3/4/2026 kl. 12:05").contains("tredje april"))
        assertEquals("for eksempel femogtyve kroner.",DanishP4.normalize("f.eks. 25 kr."))
    }

    @Test fun timingAndWorkers(){
        val s=SpeechSettings(backend="plapre4",fullThreads=2,fullWorkers=4)
        assertEquals(4,s.workers)
        assertEquals(1,s.copy(backend="plapre4nano").workers)
        assertEquals(2,s.copy(fullThreads=4).workers)
        val clip=AiAudioClip(FloatArray(24000){if(it<21600)0.2f else 0f})
        assertEquals(26400,NarrationPacing.pad(clip,200,1f).samples.size)
        assertEquals(24000,clip.samples.size)
        assertSame(clip,NarrationPacing.pad(clip,0,1f))
        assertEquals(90*3*24-2400,NarrationPacing.pad(clip,100,3f).padding)
        assertEquals(8,NarrationPacing.startup(s,0.8))
        assertEquals(5,NarrationPacing.startup(s,5.0))
        val app=ApplicationProvider.getApplicationContext<FolioApp>()
        s.copy(p4Chapter=1950,bufferProfile=3).save(app)
        assertEquals(s.copy(p4Chapter=1950,bufferProfile=3),SpeechSettings.load(app))
    }

    @Test fun governorRecoversWithoutDiscardingTheModel(){
        val g=WorkerGovernor()
        fun sample(t:Long,heat:Int=0,free:Long=900,n:Int=4)=g.sample(n,heat,false,free,t)
        assertEquals(4,sample(0).workers)
        assertEquals(3,sample(1,1).workers)
        assertEquals(2,sample(2,2).workers)
        assertEquals("heat",sample(3,3).reason)
        assertEquals("",sample(4,n=1).reason)
        assertEquals(1,sample(14000).workers)
        assertEquals(2,sample(15004).workers)
        assertEquals(3,sample(30004).workers)
        assertEquals(4,sample(45004).workers)
        assertEquals("memory",sample(45005,free=200).reason)
        assertEquals("heat and memory",sample(45006,3,200).reason)
    }
}

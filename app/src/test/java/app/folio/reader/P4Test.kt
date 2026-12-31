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
}

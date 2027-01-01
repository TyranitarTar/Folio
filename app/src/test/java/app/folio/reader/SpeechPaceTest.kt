package app.folio.reader

import org.junit.Assert.*
import org.junit.Test

class SpeechPaceTest {
    private val clip=AiAudioClip(FloatArray(24000*4),24000)
    private val voice=SpeechSettings(backend="plapre4",targetWpm=300)
    @Test fun durationAndWordCountDriveRate(){
        assertEquals(2f,SpeechPace.rate(voice,clip,10),0f)
        assertEquals(1f,SpeechPace.rate(voice,clip,20),0f)
        assertEquals(2f,SpeechPace.rate(voice,clip.copy(samples=FloatArray(120000),padding=24000),10),0f)
    }
    @Test fun boundsAndNatural(){
        assertEquals(3f,SpeechPace.rate(voice,clip,1),0f)
        assertEquals(.5f,SpeechPace.rate(voice,clip,100),0f)
        assertEquals(1.75f,SpeechPace.rate(voice.copy(targetWpm=0,rate=1.75f),clip,10),0f)
        assertFalse(voice.copy(backend="android").useWpm)
    }
    @Test fun savedWaveformIsIndependentOfPace(){
        for(backend in listOf("kokoro","supertonic","pico","plapre3","plapre4","plapre4nano")){
            val s=voice.copy(backend=backend)
            assertEquals(s.audioKey("hello"),s.copy(targetWpm=500,rate=2f,npuMode=1).audioKey("hello"))
        }
    }
}

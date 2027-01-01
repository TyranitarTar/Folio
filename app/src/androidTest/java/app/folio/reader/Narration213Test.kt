package app.folio.reader

import android.content.*
import android.os.*
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class Narration213Test {
    private val app=InstrumentationRegistry.getInstrumentation().targetContext
    @Test fun paceSwitchPreservesSourceAndCompletes(){
        val done=CountDownLatch(1)
        var problem:String?=null
        val player=AiAudioPlayer(object:AiAudioPlayer.Listener{
            override fun onCompleted(utteranceId:String){done.countDown()}
            override fun onError(utteranceId:String,message:String){problem=message;done.countDown()}
        })
        try{
            val clip=AiAudioClip(FloatArray(96000){(0.01*kotlin.math.sin(it*0.05)).toFloat()})
            val s=SpeechSettings(backend="plapre4",targetWpm=225)
            assertTrue(player.setPlaybackRate(SpeechPace.rate(s,clip,10)))
            player.play(clip,"test")
            Thread.sleep(800)
            val offset=player.pause()
            assertTrue(offset in 1 until clip.samples.size)
            assertTrue(player.setPlaybackRate(SpeechPace.rate(s.copy(targetWpm=500),clip,10)))
            assertTrue(player.resume("test"))
            assertTrue(done.await(10,TimeUnit.SECONDS))
            assertNull(problem)
        }finally{player.close()}
    }
    @Test fun privateServiceRespondsWithoutLoadingInvalidVoice(){
        val answer=CountDownLatch(1)
        val listener=Messenger(Handler(Looper.getMainLooper()){m->if(m.what==4 && m.arg1==22)answer.countDown();true})
        val conn=object:ServiceConnection{
            override fun onServiceConnected(name:ComponentName,binder:IBinder){
                Messenger(binder).send(Message.obtain().apply{what=1;arg1=22;replyTo=listener;data=Bundle().apply{putString("version","..")}})
            }
            override fun onServiceDisconnected(name:ComponentName){}
        }
        assertTrue(app.bindService(Intent(app,NpuService::class.java),conn,Context.BIND_AUTO_CREATE))
        try{assertTrue(answer.await(20,TimeUnit.SECONDS))}finally{app.unbindService(conn)}
    }
}

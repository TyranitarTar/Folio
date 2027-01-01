package app.folio.reader

import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.sync.Semaphore
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean

/** Bounded producer and real AudioTrack consumer; uses authored text and no book cursor/cache. */
@OptIn(ExperimentalCoroutinesApi::class)
internal object LiveSpeechBenchmark {
    suspend fun run(preload:Int, total:Int, rate:Float,
        progress:(String)->Unit={}, startupSeconds:Int=12, workers:Int=1, durationMinutes:Int=0, generate:suspend (Int)->AiAudioClip):JSONObject = coroutineScope {
        require(preload in 1..32 && total in 1..10000 && durationMinutes in listOf(0,10,30) && startupSeconds in 0..30)
        val ready=MutableList<CompletableDeferred<AiAudioClip>?>(total){CompletableDeferred()}
        require(workers in 1..4)
        val budget=SpeechPcmBudget(maxBytes=128L*1024*1024,maxSeconds=990.0)
        val queueLock=Any();val started=AtomicBoolean(false)
        val permits=Semaphore(preload)
        val completed=Channel<String>(Channel.UNLIMITED)
        val starts=ConcurrentHashMap<String,Long>()
        val intervals=Collections.synchronizedList(mutableListOf<Pair<Long,Long>>())
        val rows=JSONArray()
        val player=AiAudioPlayer(object:AiAudioPlayer.Listener {
            override fun onStarted(utteranceId:String){starts[utteranceId]=System.nanoTime()}
            override fun onCompleted(utteranceId:String){starts.remove(utteranceId)?.let{intervals.add(it to System.nanoTime())};completed.trySend(utteranceId)}
            override fun onError(utteranceId:String,message:String){completed.close(IllegalStateException(message))}
        })
        if(!player.setPlaybackRate(rate)){player.close();error("Audio output cannot use the requested speed.")}
        var stalls=0;var waited=0.0;var audio=0.0;var compute=0.0;var overlapping=0
        val start=System.nanoTime()
        val producer=launch(Dispatchers.Default) {
            try {
                val pending=ArrayDeque<Deferred<Triple<Long,Long,AiAudioClip>>>()
                var next=0
                for(index in 0 until total) {
                    while(next<total && pending.size<minOf(workers,preload) && (pending.isEmpty() || permits.availablePermits>0)){
                        permits.acquire()
                        val slot=next++
                        budget.acquire(slot)
                        pending.addLast(async {
                            val began=System.nanoTime()
                            val clip=generate(slot)
                            Triple(began,System.nanoTime(),clip)
                        })
                    }
                    val (began,end,clip)=pending.removeFirst().await()
                    budget.commit(index,clip.samples.size*4L,clip.samples.size.toDouble()/clip.sampleRate)
                    val seconds=(end-began)/1e9
                    synchronized(rows) {
                        rows.put(JSONObject().put("index",index).put("computeSeconds",seconds)
                            .put("audioSeconds",clip.samples.size.toDouble()/clip.sampleRate).put("generationStartedNanos",began).put("generationEndedNanos",end))
                    }
                    synchronized(queueLock) {
                        if(started.get())check(player.queueNext(clip)){"Playback queue rejected a generated passage."}
                        ready[index]!!.complete(clip)
                    }
                }
            } catch(error:Throwable){ready.forEach{it?.completeExceptionally(error)};throw error}
        }
        try {
            var initialCount=0;var buffered=0.0
            while(initialCount<minOf(preload,if(total>=12)total/4 else total)) {
                progress("Prebuffer · passage ${initialCount+1} · ${"%.1f".format(buffered/rate)} / $startupSeconds s")
                val clip=ready[initialCount]!!.await();buffered+=clip.samples.size.toDouble()/clip.sampleRate;initialCount++
                if(buffered/rate>=startupSeconds)break
            }
            val startupWall=(System.nanoTime()-start)/1e9
            synchronized(queueLock) {
                player.play(ready[0]!!.getCompleted(),"0")
                for(i in 1 until total) {
                    val pending=ready[i]!!
                    if(!pending.isCompleted)break
                    check(player.queueNext(pending.getCompleted()))
                }
                started.set(true)
            }
            val playbackStart=System.nanoTime()
            var playedCount=0
            for(index in 0 until total) {
                val deferred=checkNotNull(ready[index])
                val began=System.nanoTime();val wasReady=deferred.isCompleted
                val clip=deferred.await()
                ready[index]=null
                if(index>0 && !wasReady) {stalls++;waited+=(System.nanoTime()-began)/1e9}
                if(index>0)check(player.append(clip,"$index")){"Playback did not finish in passage order."}
                permits.release()
                progress(if(durationMinutes>0)"Live playback · $durationMinutes min · passage ${index+1} · $stalls waits" else "Live playback · passage ${index+1}/$total · $stalls queue waits")
                audio+=clip.samples.size.toDouble()/clip.sampleRate
                withTimeout((clip.samples.size*1000L/clip.sampleRate/rate).toLong()+30000) {
                    check(completed.receive()=="$index"){"Playback completion order changed."}
                }
                budget.release(index)
                synchronized(rows){rows.getJSONObject(index).put("playedAtSeconds",(System.nanoTime()-playbackStart)/1e9)}
                playedCount++
                if(durationMinutes>0 && System.nanoTime()-playbackStart>=durationMinutes*60_000_000_000L){
                    producer.cancel()
                    break
                }
            }
            val playbackSeconds=(System.nanoTime()-playbackStart)/1e9
            producer.join()
            while(rows.length()>playedCount) rows.remove(rows.length()-1)
            for(index in 0 until rows.length()) {
                compute+=rows.getJSONObject(index).getDouble("computeSeconds")
                val row=rows.getJSONObject(index)
                val overlap=intervals.any { (start,end)->start<row.getLong("generationEndedNanos") && end>row.getLong("generationStartedNanos") }
                row.put("generationOverlappedPlayback",overlap)
                if(overlap)overlapping++
            }
            val windows=(0 until rows.length()).map{rows.getJSONObject(it)}.sortedBy{it.getLong("generationStartedNanos")}
            var latest=0L
            compute=0.0
            for(window in windows){
                val end=window.getLong("generationEndedNanos")
                compute+=maxOf(0L,end-maxOf(latest,window.getLong("generationStartedNanos")))/1e9
                latest=maxOf(latest,end)
            }
            JSONObject().put("playedCount",playedCount).put("durationMinutes",durationMinutes).put("workers",workers).put("requestedPlaybackRate",rate.toDouble()).put("appliedPlaybackRate",player.state.value.playbackRate.toDouble())
                .put("lookaheadLimit",preload).put("preloadedPassages",initialCount).put("startupBufferSeconds",startupSeconds)
                .put("initialBufferedAudioSeconds",buffered).put("startupWallSeconds",startupWall).put("passages",rows).put("audioSeconds",audio).put("generationSeconds",compute)
                .put("playbackWallSeconds",playbackSeconds).put("effectiveAudioPerWallSecond",audio/playbackSeconds)
                .put("totalWallSeconds",(System.nanoTime()-start)/1e9).put("queueWaits",stalls).put("queueWaitSeconds",waited)
                .put("generationOverlappedPlayback",overlapping)
                .put("method","Live generation overlaps real AudioTrack playback. Queue waits measure waiting for ungenerated passages after presentation completion callbacks; not an acoustic gap or Bluetooth latency measurement.")
        } finally {
            // Cancellation must stop output even when joining the producer would itself suspend.
            player.close();completed.close()
            withContext(NonCancellable){producer.cancelAndJoin()}
        }
    }
}

package app.folio.reader

internal object NarrationPacing {
    val presets=linkedMapOf("Short" to listOf(100,250,750),"Natural" to listOf(200,450,1250),"Relaxed" to listOf(350,700,2000))
    fun after(clip:AiAudioClip,book:BookText,first:ReadingCursor,count:Int,s:SpeechSettings):AiAudioClip {
        if(!s.backend.isP4)return clip
        val last=book.cursor(first.sectionIndex,first.wordIndex+count-1)?:return clip
        val next=book.next(last)?:return clip
        val ms=when {
            SpeechNavigation.chapterIndex(book,last)!=SpeechNavigation.chapterIndex(book,next)->s.p4Chapter
            last.sectionIndex!=next.sectionIndex || book.paragraph(last)?.endWord==last.wordIndex+1->s.p4Paragraph
            book.sentence(last)?.endWord==last.wordIndex+1->s.p4Sentence
            else->0
        }
        return pad(clip,ms,SpeechPace.rate(s,clip,count))
    }
    // Preserve the cached waveform and its digest. Only the playback copy contains the gap.
    fun pad(clip:AiAudioClip,ms:Int,rate:Float):AiAudioClip {
        if(ms<=0)return clip
        val samples=clip.samples
        val target=(clip.sampleRate*maxOf(ms, (minOf(ms,90)*rate).toInt())/1000)
        var quiet=0
        while(quiet<minOf(target,samples.size) && kotlin.math.abs(samples[samples.lastIndex-quiet])<0.002f)quiet++
        val add=minOf(target-quiet,SpeechPcm.MAX_CLIP_SECONDS*clip.sampleRate-samples.size)
        return if(add<=0)clip else clip.copy(samples=samples.copyOf(samples.size+add),padding=add)
    }
    fun startup(s:SpeechSettings,throughput:Double):Int {
        if(!s.backend.isP4)return s.startBufferSeconds
        return when(s.bufferProfile) {
            1->5
            2->15
            3->30
            4->s.startBufferSeconds
            else->when{
                throughput<=0->minOf(6,s.startBufferSeconds)
                throughput>=1.6*s.bufferRate->5
                throughput>=1.1*s.bufferRate->6
                else->8
            }
        }
    }
    fun reserve(s:SpeechSettings):Int=if(!s.backend.isP4)180 else when(s.bufferProfile){
        1->30
        2->90
        3->300
        4->180
        else->if(s.backend=="plapre4nano")30 else 90
    }
}

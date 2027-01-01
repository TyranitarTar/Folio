package app.folio.reader

internal object SpeechPace {
    val presets=listOf(150,175,200,225,250,275,300,350,400,450,500)
    fun rate(s:SpeechSettings,clip:AiAudioClip?,words:Int):Float{
        if(!s.useWpm || clip==null || words<=0)return s.playbackRate
        val frames=clip.samples.size-clip.padding
        if(frames<=0 || clip.sampleRate<=0)return 1f
        return (s.targetWpm.toDouble()*frames/(60.0*words*clip.sampleRate)).toFloat().coerceIn(.5f,3f)
    }
}

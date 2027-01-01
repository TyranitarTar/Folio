package app.folio.reader

/** Reduce immediately. Only restore one lane after each sustained cool interval. */
internal class WorkerGovernor {
    private var ceiling=4
    private var healthySince=-1L
    private var reason=""
    data class Decision(val workers:Int,val reason:String)
    fun sample(request:Int,heat:Int,low:Boolean,spareMiB:Long,now:Long):Decision {
        val thermal=when {heat>=3->1;heat==2->2;heat==1->3;else->4}
        val memory=when {low || spareMiB<320->1;spareMiB<480->2;spareMiB<640->3;else->4}
        val cap=minOf(thermal,memory)
        if(cap<=ceiling){
            ceiling=cap
            healthySince=-1
            reason=when{
                cap==4->""
                thermal==memory->"heat and memory"
                thermal<memory->"heat"
                else->"memory"
            }
        }else{
            if(healthySince<0)healthySince=now
            if(now-healthySince>=15000L){
                ceiling++
                healthySince=now
                if(ceiling==4)reason=""
            }
        }
        return Decision(minOf(request,ceiling),if(request>ceiling)reason else "")
    }
}

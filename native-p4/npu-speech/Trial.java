package app.folio.nputrial;
import android.app.*;
import android.content.*;
import android.media.*;
import android.net.Uri;
import android.os.*;
import android.view.*;
import android.widget.*;
import java.util.concurrent.*;
import app.folio.reader.P4Native;
import java.io.*;
import java.util.*;
import java.nio.*;
import java.net.*;
import java.util.concurrent.atomic.AtomicBoolean;

public class Trial extends Activity {
    private native int enable(int count);
    static final AtomicBoolean busy=new AtomicBoolean();
    volatile Batch batch;
    volatile boolean cancel;
    ExecutorService pool;
    Spinner workers,duration;
    Button stop,clear;
    long minFree,peakRss;
    int peakHeat;
    final String[] extra={
        "Lidt efter hørte hun trin på trappen, men ingen bankede på.",
        "Det regnede stadig, da de nåede frem til den lille station.",
        "Ved siden af kaffekoppen lå en nøgle og et brev fra hendes bror.",
        "Han tog sin jakke og fulgte stien ned til vandet.",
        "Hvis vi skynder os, kan vi nå den sidste færge inden solnedgang.",
        "Hun slog op på den første side og læste ordene højt.",
        "I morgen ville hun spørge sin far, hvad han vidste om huset.",
        "En lille pige stod på perronen med en rød kuffert.",
        "Da klokken slog tolv, var gaden foran hotellet helt stille.",
        "Ingen af dem havde lagt mærke til, at døren stod åben."
    };
    final StringBuilder log=new StringBuilder();
    final String[] texts={"Hun åbner forsigtigt sin bog og finder sin gamle plads.",
        "Udenfor skinner solen gennem vinduet mens katten sover ved døren."};
    final float[][] clips=new float[2][];

    String failure;
    TextView report,status;
    LinearLayout layout;
    Button download,importZip,run,remove,playCpu,playHybrid;
    Spinner depth,voice;
    Pack pack;
    AudioTrack player;
    void progress(String s){runOnUiThread(()->status.setText(s));}
    void line(String s){
        String text=log.append(s).append("\n").toString();
        getSharedPreferences("speech",0).edit().putString("last",text).commit();
        runOnUiThread(()->report.setText(text));
    }
    void step(String s){progress(s);line(s);}
    TextView label(String t,int size){
        TextView v=new TextView(this);v.setTextSize(size);v.setTextColor(0xff183c36);
        v.setText(t);v.setPadding(0,12,0,12);layout.addView(v);return v;
    }
    Button button(String t,Runnable action){
        Button b=new Button(this);b.setText(t);b.setAllCaps(false);
        b.setOnClickListener(v->action.run());layout.addView(b);return b;
    }
    Spinner options(String... names){
        Spinner s=new Spinner(this);s.setAdapter(new ArrayAdapter<String>(this,android.R.layout.simple_spinner_dropdown_item,names));
        layout.addView(s);return s;
    }
    void refresh(){
        boolean idle=!busy.get(),ready=pack.ready();
        for(View v:new View[]{download,importZip}){v.setVisibility(ready?View.GONE:View.VISIBLE);v.setEnabled(idle);}
        for(View v:new View[]{depth,voice,run,remove,workers,duration,clear}){v.setVisibility(ready?View.VISIBLE:View.GONE);v.setEnabled(idle);}
        stop.setEnabled(!idle&&ready);
        playCpu.setEnabled(idle&&clips[0]!=null);playHybrid.setEnabled(idle&&clips[1]!=null);
    }
    interface Job{void execute()throws Exception;}
    void work(Job job){
        if(!busy.compareAndSet(false,true))return;
        stopAudio();refresh();getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        new Thread(()->{
            try{job.execute();}
            catch(Throwable e){step("Stopped · "+(failure==null?e.toString():failure));}
            finally{busy.set(false);runOnUiThread(()->{getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);refresh();});}
        },"Folio speech").start();
    }
    public void onCreate(Bundle b){
        super.onCreate(b);
        ScrollView sc=new ScrollView(this);layout=new LinearLayout(this);layout.setOrientation(LinearLayout.VERTICAL);
        int p=(int)(20*getResources().getDisplayMetrics().density);layout.setPadding(p,p,p,2*p);
        sc.addView(layout);setContentView(sc);
        sc.setOnApplyWindowInsetsListener((view,in)->{
            android.graphics.Insets i=in.getInsets(WindowInsets.Type.systemBars());
            view.setPadding(i.left,i.top,i.right,i.bottom);return in;});
        label("Folio   /   Danish speech",25);
        label("Test 4 · Plapre 4 · CPU vs hybrid NPU\nKeep open. Repeat the same setting to measure cached startup. Changing passage count replaces the cache.",16);
        try{pack=new Pack(this);}catch(Exception e){label(e.toString(),16);return;}
        status=label(pack.ready()?"Ready":"One-time install · 1.37 GB in this test app only",16);
        download=button("Download Plapre 4 from GitHub",()->work(()->{
            progress("Connecting to GitHub…");
            URLConnection c=new URL(pack.catalog.getString("url")).openConnection();
            c.setConnectTimeout(20000);c.setReadTimeout(60000);
            try(InputStream f=c.getInputStream()){pack.install(f);}progress("Verified · ready");
        }));
        importZip=button("Import plapre4-da-v1.zip",()->startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE),21));
        depth=options("23 NPU sections","16 NPU sections","8 NPU sections","1 section · compatibility");
        workers=options("2 passages together","4 passages together","1 passage");
        duration=options("Quick comparison · 4 sentences","1 minute · hybrid","5 minutes · hybrid","15 minutes · hybrid");
        voice=options("Freja","Søren");
        run=button("Compare speech",()->{
            int n=new int[]{23,16,8,1}[depth.getSelectedItemPosition()],v=voice.getSelectedItemPosition();
            int lanes=new int[]{2,4,1}[workers.getSelectedItemPosition()],sec=new int[]{0,60,300,900}[duration.getSelectedItemPosition()];
            cancel=false;
            work(()->test(n,v,lanes,sec));
        });
        stop=button("Stop test",()->{cancel=true;progress("Stopping…");});
        playCpu=button("Play CPU sample",()->play(0));playHybrid=button("Play hybrid sample",()->play(1));
        button("Stop audio",this::stopAudio);
        button("Copy results",()->getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("Folio speech",report.getText())));
        report=label(getSharedPreferences("speech",0).getString("last",""),15);report.setTextIsSelectable(true);
        clear=button("Clear compiled graphs",()->work(()->{Graphs.clear(this);progress("Compiled cache cleared");}));
        remove=button("Remove test voice files",()->new AlertDialog.Builder(this).setMessage("Remove 1.37 GB from this test app? Folio is unaffected.")
            .setPositiveButton("Remove",(d,w)->work(()->{Graphs.clear(this);pack.remove();progress("Test copy removed");})).setNegativeButton("Cancel",null).show());
        label("AI-generated speech · syv.ai Plapre 4 · CC BY 4.0",13);refresh();
    }
    protected void onActivityResult(int request,int result,Intent intent){
        super.onActivityResult(request,result,intent);
        if(request==21&&result==RESULT_OK&&intent!=null)work(()->{
            try(InputStream in=getContentResolver().openInputStream(intent.getData())){pack.install(in);}progress("Verified · ready");
        });
    }
    void stopAudio(){if(player!=null){player.release();player=null;}}
    protected void onStop(){stopAudio();super.onStop();}
    void play(int k){
        stopAudio();float[] x=clips[k];
        player=new AudioTrack.Builder().setAudioAttributes(new AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).setUsage(AudioAttributes.USAGE_MEDIA).build())
            .setAudioFormat(new AudioFormat.Builder().setSampleRate(24000).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).setEncoding(AudioFormat.ENCODING_PCM_FLOAT).build())
            .setBufferSizeInBytes(x.length*4).setTransferMode(AudioTrack.MODE_STATIC).build();
        if(player.write(x,0,x.length,AudioTrack.WRITE_BLOCKING)==x.length)player.play();
        else progress("Audio output unavailable");
    }
    void check(int reserve)throws Exception{
        int heat=getSystemService(PowerManager.class).getCurrentThermalStatus();
        ActivityManager.MemoryInfo m=new ActivityManager.MemoryInfo();
        getSystemService(ActivityManager.class).getMemoryInfo(m);
        if(cancel)throw new IOException("Cancelled");
        peakHeat=Math.max(heat,peakHeat);
        minFree=Math.min(minFree,m.availMem/1048576);
        try(BufferedReader br=new BufferedReader(new FileReader("/proc/self/status"))){
            String l;while((l=br.readLine())!=null)if(l.startsWith("VmHWM:"))peakRss=Math.max(peakRss,Long.parseLong(l.split("\\s+")[1])/1024);
        }catch(Exception ignored){}
        if(heat>=3)throw new IOException("Phone too warm. Let it cool.");
        if(m.lowMemory||m.availMem<m.threshold+reserve*1048576L)throw new IOException("Low memory. Close apps or try fewer sections.");
    }
    public boolean span(int i,float[] x,float[] r,float[] out){
        Batch group=batch;
        if(cancel){group.abort("Cancelled");return false;}
        return group.submit(i,x,r,out);
    }
    static String fmt(String f,Object... args){return String.format(Locale.US,f,args);}
    String text(int k){int j=k%(extra.length+2);return j<2?texts[j]:extra[j-2];}
    float[][] group(long id,int v,int first,int lanes,Graphs graphs)throws Exception{
        Batch g=new Batch(lanes,graphs);batch=g;
        List<Future<float[]>> tasks=new ArrayList<>();
        for(int i=0;i<lanes;i++){
            int lane=i;
            String words=first<0?"Hun læser videre.":text(first+i);
            tasks.add(pool.submit(()->{
                try{
                    float[] y=P4Native.generate(id,v,words,lane,Math.min(4,8/lanes));
                    double power=0;
                    for(float sample:y)power+=sample*sample;
                    if(y.length<6000||y.length>480000||!(power/y.length>1e-7)||!Double.isFinite(power))throw new IOException("Invalid speech");
                    return y;
                }catch(Throwable e){g.abort(e.toString());throw e;}
                finally{g.done();}
            }));
        }
        float[][] audio=new float[lanes][];
        Exception problem=null;
        for(int j=0;j<lanes;j++){
            try{audio[j]=tasks.get(j).get();}
            catch(ExecutionException e){problem=e;}
        }
        if(problem!=null)throw new IOException(g.error,problem);
        return audio;
    }
    double measure(long id,int v,Graphs graphs,int lanes,int seconds)throws Exception{
        String name=graphs==null?"CPU":"Hybrid";
        int mode=graphs==null?0:1;
        step(name+" · warming up");
        group(id,v,-1,lanes,graphs);
        if(graphs!=null){graphs.calls=graphs.pairs=graphs.nanos=0;}
        int count=0,words=0,lastWords=0;
        long samples=0,start=System.nanoTime(),last=start,now;
        float[][] first=new float[4][];
        StringBuilder lengths=new StringBuilder();
        do{
            check(500);
            float[][] audio=group(id,v,count,lanes,graphs);
            for(float[] y:audio){
                if(count<4){first[count]=y;lengths.append(fmt(" %.2f",y.length/24000.));}
                samples+=y.length;
                words+=text(count++).split(" ").length;
            }
            if(count==4){
                float[] clip=Arrays.copyOf(first[0],first[0].length+6000+first[1].length);
                System.arraycopy(first[1],0,clip,first[0].length+6000,first[1].length);
                clips[mode]=clip;
            }
            now=System.nanoTime();
            String point=fmt("%s · %d s · %d passages · %.0f WPM",name,(now-start)/1000000000,count,words*60e9/(now-start));
            progress(point);
            if(now-last>=30000000000L){
                line(point+fmt(" · interval %.0f WPM · heat %d · peak %d MiB", (words-lastWords)*60e9/(now-last),peakHeat,peakRss));
                last=now;lastWords=words;
            }
        }while(count<4||now-start<seconds*1000000000L);
        check(400);
        double elapsed=(now-start)/1e9;
        line(fmt("%s · %.0f WPM · %.2f× real time · %.2f s generation · %d words · first four durations%s s",name,words*60/elapsed,samples/24000./elapsed,elapsed,words,lengths));
        if(graphs!=null){
            if(graphs.calls==0||graphs.pairs%graphs.sessions.size()!=0)throw new IOException("Invalid NPU call count");
            line(fmt("%d HTP calls · %.0f µs/call · %.1f%% batch occupancy",graphs.calls,graphs.nanos/1e3/graphs.calls,100.*graphs.pairs/graphs.calls/lanes));
        }
        return words*60/elapsed;
    }
    void test(int n,int v,int lanes,int seconds)throws Exception{
        failure=null;Arrays.fill(clips,null);log.setLength(0);peakHeat=0;peakRss=0;minFree=Long.MAX_VALUE;
        line(Build.MODEL+" · Test 4 · "+(v==0?"Freja":"Søren")+" · "+n+" sections · "+lanes+" passages · "+seconds+" s");
        line("CPU 1 × 4 · hybrid "+lanes+" × "+Math.min(4,8/lanes)+" · HTP FP16 only for offloaded sections");
        check(2200);step("Loading Plapre 4");
        System.loadLibrary("folio_p4");
        long start=System.nanoTime();
        long id=P4Native.open(pack.folder.getAbsolutePath(),false,4);
        pool=Executors.newFixedThreadPool(lanes);
        try{
            line(fmt("Model load %.2f s",(System.nanoTime()-start)/1e9));
            double cpu=measure(id,v,null,1,0);
            boolean recover=getSharedPreferences("speech",0).getBoolean("preparing",false);
            if(recover){Graphs.clear(this);line("Interrupted setup · cleared previous cache");}
            for(int attempt=0;attempt<2;attempt++){
                boolean cache=!recover&&attempt==0;
                try(Graphs graphs=new Graphs(this,lanes)){
                    step(cache?"Preparing NPU":"Preparing without cache");
                    getSharedPreferences("speech",0).edit().putBoolean("preparing",true).commit();
                    long t=System.nanoTime();
                    try{
                        graphs.setup(n,cache);
                        if(enable(n)!=n)throw new IOException("Cannot enable NPU");
                        line(fmt("NPU setup %.2f s · %d reused · %d saved · %d MiB cache",(System.nanoTime()-t)/1e9,graphs.hits,graphs.writes,Graphs.size(this)));
                        getSharedPreferences("speech",0).edit().putBoolean("preparing",false).commit();
                        double hybrid=measure(id,v,graphs,lanes,seconds);
                        step(seconds==0?fmt("Complete · %.2f× CPU throughput",hybrid/cpu):fmt("Complete · %.0f sustained WPM",hybrid));
                        break;
                    }catch(Exception e){
                        check(800);
                        if(!cache||clips[1]!=null)throw e;
                        line("Retrying without cache · "+e);
                        Graphs.clear(this);
                    }finally{enable(0);}
                }
            }
        }finally{
            getSharedPreferences("speech",0).edit().putBoolean("preparing",false).commit();
            pool.shutdown();
            while(!pool.awaitTermination(1,TimeUnit.SECONDS)){}
            batch=null;P4Native.close(id);
            line(fmt("Peak process %d MiB · minimum free %d MiB · peak thermal %d",peakRss,minFree,peakHeat));
        }
    }
}

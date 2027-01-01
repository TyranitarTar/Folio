package app.folio.reader;
import java.io.*;
import java.util.*;
import java.nio.*;
import ai.onnxruntime.*;
import android.os.Build;

final class NpuGraphs implements AutoCloseable, NpuBatch.Kernel {
    final NpuService ui;
    final int lanes;
    final ArrayList<OrtSession> sessions=new ArrayList<>();
    final Map<String,OnnxTensor> in=new HashMap<>(),out=new HashMap<>();
    final FloatBuffer a,b,state,qkv;
    long calls,pairs,nanos;
    int hits,writes;
    boolean cache=true;
    File folder;
    OrtEnvironment env;
    static FloatBuffer buffer(int n){return ByteBuffer.allocateDirect(n*4).order(ByteOrder.nativeOrder()).asFloatBuffer();}
    NpuGraphs(NpuService ui,int lanes){
        this.ui=ui;this.lanes=lanes;
        int size=2048*lanes;
        a=buffer(size);b=buffer(size);state=buffer(size);qkv=buffer(size*3);
    }
    static File cacheDir(android.content.Context ui){return new File(ui.getCacheDir(),"htp4");}
    static long size(android.content.Context ui){
        long sum=0;File[] list=cacheDir(ui).listFiles();
        if(list!=null)for(File f:list)sum+=f.length();
        return sum/1048576;
    }
    static void clear(android.content.Context ui){
        File[] list=cacheDir(ui).listFiles();
        if(list!=null)for(File f:list)f.delete();
    }
    private Map<String,String> options(){
        Map<String,String> opts=new HashMap<>();
        opts.put("backend_path",ui.getApplicationInfo().nativeLibraryDir+"/libQnnHtp.so");
        opts.put("enable_htp_fp16_precision","1");
        opts.put("htp_performance_mode","sustained_high_performance");
        return opts;
    }
    OrtSession create(ByteBuffer graph,File load,File save)throws Exception{
        try(OrtSession.SessionOptions opt=new OrtSession.SessionOptions()){
            opt.setIntraOpNumThreads(1);
            opt.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.NO_OPT);
            opt.addConfigEntry("session.disable_cpu_ep_fallback","1");
            if(save!=null){
                opt.addConfigEntry("ep.context_enable","1");
                opt.addConfigEntry("ep.context_embed_mode","1");
                opt.addConfigEntry("ep.context_file_path",save.getAbsolutePath());
            }
            opt.addQnn(options());
            return load!=null?env.createSession(load.getAbsolutePath(),opt):env.createSession(graph,opt);
        }
    }
    void setup(int n,boolean allow)throws Exception{
        String dir=ui.getApplicationInfo().nativeLibraryDir;
        android.system.Os.setenv("ADSP_LIBRARY_PATH",dir+";/vendor/lib/rfsa/adsp;/vendor/dsp;/system/lib/rfsa/adsp;/dsp",true);
        env=OrtEnvironment.getEnvironment();
        folder=cacheDir(ui);folder.mkdirs();
        String key="q242-ort129-v1-"+ui.pack.folder.getName()+"-"+lanes+"-"+Integer.toHexString(Build.FINGERPRINT.hashCode())+"-";
        File[] files=folder.listFiles();
        if(files!=null)for(File f:files)if(!f.getName().startsWith(key)||!allow)f.delete();
        cache=allow;
        ByteBuffer graph=null;
        for(int i=0;i<n;i++){
            ui.check(800);
            File file=new File(folder,key+i+".onnx");
            File tmp=new File(folder,"pending.onnx");tmp.delete();
            ui.progress("Preparing section "+(i+1)+" / "+n+" · "+hits+" reused");
            if(file.isFile()){
                try{sessions.add(create(null,file,null));hits++;continue;}
                catch(Exception e){file.delete();ui.line("Rebuilding cached section "+i+" · "+e.getClass().getSimpleName());}
            }
            if(graph==null){
                graph=ByteBuffer.allocateDirect(50348834);
                try(InputStream f=new java.util.zip.GZIPInputStream(ui.getAssets().open("npu/blank.bin"))){
                    byte[] buf=new byte[65536];int k;
                    while((k=f.read(buf))!=-1)graph.put(buf,0,k);
                    if(graph.hasRemaining())throw new IOException("Incomplete template");graph.clear();
                }
                for(int offset:new int[]{50348740,50348769,50348795,50348822}){
                    if(graph.get(offset)!=2)throw new IOException("Unexpected template");
                    graph.put(offset,(byte)(2*lanes));
                }
            }
            ui.pack.fill(graph,i);
            if(cache && folder.getUsableSpace()>850000000L){
                try{
                    sessions.add(create(graph,null,tmp));
                    if(tmp.length()>1024 && tmp.renameTo(file))writes++;
                    else {cache=false;ui.line("Cache file unavailable · continuing in memory");}
                    continue;
                }catch(Exception e){
                    cache=false;tmp.delete();graph.clear();
                    ui.line("Cache skipped · "+e.getClass().getSimpleName());
                }
            }
            sessions.add(create(graph,null,null));
        }
        long[] shape={2*lanes,1024};
        in.put("attention",OnnxTensor.createTensor(env,a,shape));
        in.put("residual",OnnxTensor.createTensor(env,b,shape));
        out.put("state",OnnxTensor.createTensor(env,state,shape));
        out.put("packed",OnnxTensor.createTensor(env,qkv,new long[]{2*lanes,3072}));
    }
    public void run(int section,int used,float[][] x,float[][] r,float[][] y)throws Exception{
        long start=System.nanoTime();
        a.clear();b.clear();
        for(int j=0;j<lanes;j++){a.put(x[j%used]);b.put(r[j%used]);}
        a.rewind();b.rewind();
        try(OrtSession.Result values=sessions.get(section).run(in,out)){
            state.rewind();qkv.rewind();
            for(int j=0;j<used;j++){
                state.get(y[j],0,2048);qkv.get(y[j],2048,6144);
            }
        }
        calls++;pairs+=used;nanos+=System.nanoTime()-start;
    }
    public void close(){
        for(OnnxTensor t:in.values())t.close();
        for(OnnxTensor t:out.values())t.close();
        for(OrtSession s:sessions)try{s.close();}catch(Exception ignored){}
        sessions.clear();
    }
}

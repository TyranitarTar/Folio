package app.folio.nputrial;

import android.app.*;
import android.os.*;
import android.widget.*;
import android.content.*;
import android.view.*;
import android.graphics.Color;
import ai.onnxruntime.*;
import java.util.*;
import java.io.*;
import java.nio.FloatBuffer;

public class Trial extends Activity {
    TextView report;
    Button run;
    TextView status;
    final StringBuilder log=new StringBuilder();
    void line(String s){
        log.append(s).append("\n");
        String text=log.toString();
        getSharedPreferences("test",0).edit().putString("last",text).commit();
        runOnUiThread(()->{report.setText(text); if(s.startsWith("Batch")||s.startsWith("\nComplete")||s.startsWith("Stopped"))status.setText(s.trim());});
    }
    TextView label(String text,int size){
        TextView v=new TextView(this);
        v.setText(text); v.setTextSize(size); v.setTextColor(Color.rgb(27,54,49));
        v.setPadding(0,14,0,14); return v;
    }
    public void onCreate(Bundle b){
        super.onCreate(b);
        ScrollView sc=new ScrollView(this);
        LinearLayout l=new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        int p=(int)(22*getResources().getDisplayMetrics().density);
        l.setPadding(p,2*p,p,2*p); sc.addView(l); setContentView(sc);
        sc.setOnApplyWindowInsetsListener((view,in)->{
            android.graphics.Insets i=in.getInsets(WindowInsets.Type.systemBars());
            view.setPadding(i.left,i.top,i.right,i.bottom);return in;
        });
        l.addView(label("Folio   /   Plapre 4",26));
        l.addView(label("Test 2 · Two Plapre 4 graphs, batches 1–32. Lower µs per row is better. Keep this screen open.",16));
        run=new Button(this);run.setText("Run CPU + NPU test");l.addView(run);
        status=label("Ready",15);l.addView(status);
        Button copy=new Button(this);copy.setText("Copy results");l.addView(copy);
        report=label(getSharedPreferences("test",0).getString("last","Keep this screen open during the test."),16);
        report.setTextIsSelectable(true);l.addView(report);
        copy.setOnClickListener(v->getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("Folio NPU",report.getText())));
        run.setOnClickListener(v->{
            status.setText("Preparing…");run.setEnabled(false);sc.setKeepScreenOn(true);log.setLength(0);
            new Thread(()->{
                try { test(); }
                catch(Throwable t){line("Stopped · "+error(t));}
                finally {runOnUiThread(()->{run.setEnabled(true);sc.setKeepScreenOn(false);});}
            }).start();
        });
    }
    static String error(Throwable t){
        String s=t.toString();
        return s.length()>700?s.substring(0,350)+" … "+s.substring(s.length()-330):s;
    }
    void test() throws Exception {
        line(Build.MODEL+" · "+Build.SOC_MODEL+" · Android "+Build.VERSION.RELEASE+"\nPlapre 4 test 2 · QNN 2.42 · ORT 1.29");
        String dir=getApplicationInfo().nativeLibraryDir;
        android.system.Os.setenv("ADSP_LIBRARY_PATH",dir+";/vendor/lib/rfsa/adsp;/vendor/dsp;/system/lib/rfsa/adsp;/dsp",true);
        OrtEnvironment env=OrtEnvironment.getEnvironment();
        line("Providers: "+OrtEnvironment.getAvailableProviders());
        line("HTP only · no CPU fallback · 100 timed calls");
        int passes=0;
        for(int mode=0;mode<2;mode++){
            passes+=runGraph(env,mode);
        }
        line("\nComplete · "+passes+"/12 NPU checks passed");
    }
    int runGraph(OrtEnvironment env,int mode)throws Exception{
        line(mode==0?"\nFFN 0":"\nAttention output 0 → FFN → QKV 1");
        byte[] graph;
        try(InputStream f=getAssets().open(mode==0?"layer.onnx":"span.onnx")){graph=f.readAllBytes();}
        int passes=0;
        for(int batch:new int[]{1,2,4,8,16,32}){
            int heat=getSystemService(PowerManager.class).getCurrentThermalStatus();
            if(heat>=3)throw new IOException("Phone too warm. Retry later.");
            for(int offset:Shapes.OFFSETS[mode])graph[offset]=(byte)batch;
            line("Batch "+batch+ (mode==0?" · FFN":" · combined")+" · thermal "+heat);
            Random r=new Random(42);
            float[] x=new float[1024*batch],skip=new float[x.length];
            for(int i=0;i<x.length;i++)x[i]=(float)r.nextGaussian();
            for(int i=0;i<x.length;i++)skip[i]=(float)r.nextGaussian();
            long[] shape={batch,1024};
            try(OnnxTensor tensor=OnnxTensor.createTensor(env,FloatBuffer.wrap(x),shape);
                OnnxTensor residual=OnnxTensor.createTensor(env,FloatBuffer.wrap(skip),shape)){
                Map<String,OnnxTensor> inputs=new HashMap<>();
                inputs.put(mode==0?"normalized":"attention",tensor);
                if(mode==1)inputs.put("residual",residual);
                float[][] reference=mode==0?new float[][]{new float[x.length]}:
                    new float[][]{new float[x.length],new float[3*x.length]};
                double cpu=bench(env,graph,inputs,reference,false,batch);
                try{
                    double npu=bench(env,graph,inputs,reference,true,batch);
                    line(String.format(Locale.US,"Passed · %.2f× CPU",cpu/npu));passes++;
                }catch(Exception e){line("NPU failed · "+error(e));}
            }
        }
        return passes;
    }
    double bench(OrtEnvironment env,byte[] graph,Map<String,OnnxTensor> inputs,float[][] refs,boolean npu,int batch)throws Exception {
        try(OrtSession.SessionOptions opt=new OrtSession.SessionOptions()){
            opt.setIntraOpNumThreads(4);
            opt.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.NO_OPT);
            if(npu){
                Map<String,String> opts=new HashMap<>();
                opts.put("backend_path",getApplicationInfo().nativeLibraryDir+"/libQnnHtp.so");
                opts.put("enable_htp_fp16_precision","1");
                opts.put("htp_performance_mode","sustained_high_performance");
                opt.addConfigEntry("session.disable_cpu_ep_fallback","1");
                opt.addQnn(opts);
            }
            long start=System.nanoTime();
            try(OrtSession session=env.createSession(graph,opt)){
                long init=(System.nanoTime()-start)/1000000;
                long[] samples=new long[100];
                for(int i=-10;i<=samples.length;i++){
                    long t=System.nanoTime();
                    try(OrtSession.Result result=session.run(inputs)){
                        if(i==0){
                            if(result.size()!=refs.length)throw new IOException("Wrong output count");
                            for(int index=0;index<refs.length;index++){
                            float[] ref=refs[index];
                            FloatBuffer y=((OnnxTensor)result.get(index)).getFloatBuffer();
                            if(y.remaining()!=ref.length)throw new IOException("Wrong output size");
                            double sq=0,norm=0;
                            for(int j=0;j<ref.length;j++){
                                float value=y.get();
                                if(!Float.isFinite(value))throw new IOException("Nonfinite output");
                                if(!npu)ref[j]=value;
                                double d=value-ref[j];sq+=d*d;norm+=ref[j]*ref[j];
                            }
                            if(!(norm>0))throw new IOException("Empty reference");
                            double relative=Math.sqrt(sq/norm);
                            if(npu)line(String.format(Locale.US,"%s error %.3f%%",refs.length==1?"FFN":index==0?"State":"QKV",100*relative));
                            if(relative>.02)throw new IOException("Error exceeds 2%");
                            }
                        }
                    }
                    if(i>0)samples[i-1]=System.nanoTime()-t;
                }
                Arrays.sort(samples,0,100);
                double median=(samples[49]+samples[50])/2000.0/batch;
                line(String.format(Locale.US,"%s · %.1f µs/row · p95 %.1f · %.0f µs/call · setup %d ms",npu?"NPU FP16":"CPU ×4",median,samples[94]/1000.0/batch,median*batch,init));
                return median;
            }
        }
    }
}

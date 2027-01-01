package app.folio.reader;

// One cohort per group of sentences. Each worker supplies the two guidance rows.
final class NpuBatch {
    interface Kernel { void run(int section,int used,float[][] x,float[][] r,float[][] out)throws Exception; }
    final Kernel kernel;
    final float[][] x,r,out;
    int live,pending,section,epoch;
    String error;
    NpuBatch(int workers,Kernel k){
        live=workers;kernel=k;x=new float[live][];r=x.clone();out=x.clone();
    }
    synchronized void abort(String reason){if(error==null)error=reason;notifyAll();}
    synchronized void done(){
        live--;
        if(pending>0 && live==pending && error==null)flush();
    }
    private void flush(){
        try{kernel.run(section,pending,x,r,out);}
        catch(Throwable ex){abort("Section "+section+" · "+ex);}
        pending=0;epoch++;notifyAll();
    }
    synchronized boolean submit(int i,float[] a,float[] b,float[] z){
        if(error!=null)return false;
        int ticket=epoch;
        if(pending==0)section=i;
        if(section!=i){abort("Mismatched section");return false;}
        x[pending]=a;r[pending]=b;out[pending++]=z;
        if(pending==live)flush();
        long limit=System.nanoTime()+15000000000L;
        while(ticket==epoch && error==null){
            try{
                long remain=limit-System.nanoTime();
                if(remain<=0){abort("Worker timeout");break;}
                wait(1+remain/1000000);
            }catch(InterruptedException e){Thread.currentThread().interrupt();abort("Interrupted");}
        }
        return error==null;
    }
}

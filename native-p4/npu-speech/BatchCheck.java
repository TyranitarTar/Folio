package app.folio.nputrial;
import java.util.concurrent.*;
class BatchCheck {
    public static void main(String[] args)throws Exception{
        for(int lanes:new int[]{1,2,4}){
            ExecutorService pool=Executors.newFixedThreadPool(lanes);
            for(int round=0;round<12;round++){
                boolean fail=round==11;
                Batch g=new Batch(lanes,(s,n,x,y,z)->{
                    if(fail&&s==12)throw new Exception("injected");
                    for(int i=0;i<n;i++)z[i][0]=x[i][0]+y[i][0]+s;
                });
                Future<?>[] results=new Future[lanes];
                for(int w=0;w<lanes;w++){
                    int id=w;
                    results[w]=pool.submit(()->{
                        try{
                            for(int i=0;i<23*(35+id*9);i++){
                                float[] out={0};
                                if(!g.submit(i%23,new float[]{id*10000},new float[]{i},out)){
                                    if(fail&&i==12)return;
                                    throw new AssertionError(g.error);
                                }
                                if(out[0]!=id*10000+i+i%23)throw new AssertionError("crossed streams");
                            }
                        }finally{g.done();}
                    });
                }
                for(Future<?> f:results)f.get(10,TimeUnit.SECONDS);
                if(fail!=(g.error!=null))throw new AssertionError();
            }
            pool.shutdown();
            System.out.println("passed "+lanes+" lanes");
        }
    }
}

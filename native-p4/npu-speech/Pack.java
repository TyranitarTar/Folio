package app.folio.nputrial;
import java.io.*;
import java.util.*;
import java.util.zip.*;
import java.security.*;
import org.json.*;
import java.nio.*;
import java.nio.channels.FileChannel;

final class Pack {
    final File folder;
    final Trial ui;
    final JSONObject catalog;
    Pack(Trial ui)throws Exception{
        this.ui=ui;
        folder=new File(ui.getFilesDir(),"plapre");
        folder.mkdirs();
        catalog=new JSONObject(new String(asset("pack.json"),"UTF-8"));
    }
    byte[] asset(String name)throws IOException{
        try(InputStream in=ui.getAssets().open(name)){return in.readAllBytes();}
    }
    boolean ready(){return new File(folder,"verified").isFile();}
    void remove()throws IOException{
        for(File f:Objects.requireNonNull(folder.listFiles()))if(!f.delete())throw new IOException("Cannot remove "+f.getName());
    }
    void install(InputStream source)throws Exception{
        if(ready())return;
        remove();
        if(folder.getUsableSpace()<1600000000L)throw new IOException("Free 1.6 GB for Plapre 4");
        Map<String,JSONObject> required=new HashMap<>();
        JSONArray files=catalog.getJSONArray("files");
        for(int i=0;i<files.length();i++){
            JSONObject spec=files.getJSONObject(i);
            required.put(spec.getString("name"),spec);
        }
        byte[] buffer=new byte[131072];
        long total=0,last=-1;
        try(ZipInputStream zip=new ZipInputStream(new BufferedInputStream(source,262144))){
            ZipEntry entry;
            while((entry=zip.getNextEntry())!=null){
                String name=entry.getName();
                JSONObject spec=required.remove(name);
                if(spec==null)throw new IOException("Select the original full Plapre 4 ZIP");
                MessageDigest hash=MessageDigest.getInstance("SHA-256");
                long left=spec.getLong("bytes");
                try(OutputStream out=new FileOutputStream(new File(folder,name))){
                    int n;
                    while((n=zip.read(buffer))!=-1){
                        if((left-=n)<0)throw new IOException("Oversized file");
                        out.write(buffer,0,n);hash.update(buffer,0,n);
                        total+=n;
                        if(total/5000000!=last){last=total/5000000;ui.progress("Installing · "+total/1000000+" / 1366 MB");}
                    }
                }
                String hex=String.format(Locale.US,"%064x",new java.math.BigInteger(1,hash.digest()));
                if(left!=0||!hex.equals(spec.getString("sha256")))throw new IOException("Integrity check failed for "+name);
            }
            if(!required.isEmpty())throw new IOException("Missing voice files");
            new File(folder,"verified").createNewFile();
        }finally{if(!ready())remove();}
    }
    // Place trained parameters in the validated batch-two graph. Safetensors stores
    // output-major matrices, ONNX MatMul needs input-major.
    void fill(ByteBuffer graph,int i)throws Exception{
        JSONArray layout=new JSONArray(new String(asset("layout.json"),"UTF-8"));
        try(RandomAccessFile f=new RandomAccessFile(new File(folder,"model.safetensors"),"r")){
            int size=(int)Long.reverseBytes(f.readLong());
            byte[] header=new byte[size];f.readFully(header);
            JSONObject meta=new JSONObject(new String(header,"UTF-8"));
            for(int j=0;j<layout.length();j++){
                JSONArray item=layout.getJSONArray(j);
                JSONObject spec=meta.getJSONObject("flow_lm.transformer.layers."+(i+item.getInt(1))+"."+item.getString(2));
                JSONArray shape=spec.getJSONArray("shape"), range=spec.getJSONArray("data_offsets");
                long length=range.getLong(1)-range.getLong(0);
                IntBuffer src=f.getChannel().map(FileChannel.MapMode.READ_ONLY,8L+size+range.getLong(0),length).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer();
                graph.position(item.getInt(0));
                IntBuffer dst=graph.slice().order(ByteOrder.LITTLE_ENDIAN).asIntBuffer();
                if(shape.length()==1){dst.put(src);continue;}
                int rows=shape.getInt(0),cols=shape.getInt(1);
                for(int r=0;r<rows;r+=32)for(int c=0;c<cols;c++)
                    for(int k=r;k<r+32;k++)dst.put(c*rows+k,src.get(k*cols+c));
            }
        }
        graph.clear();
    }
}

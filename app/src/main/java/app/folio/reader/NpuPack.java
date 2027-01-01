package app.folio.reader;
import java.io.*;
import java.util.*;
import java.util.zip.*;
import java.security.*;
import org.json.*;
import java.nio.*;
import java.nio.channels.FileChannel;

final class NpuPack {
    final File folder;
    final NpuService ui;
    NpuPack(NpuService ui, File dir){this.ui=ui;folder=dir;}
    byte[] asset(String name)throws IOException{
        try(InputStream in=ui.getAssets().open("npu/"+name)){
            ByteArrayOutputStream data=new ByteArrayOutputStream();
            byte[] buf=new byte[4096]; int k;
            while((k=in.read(buf))!=-1)data.write(buf,0,k);
            return data.toByteArray();
        }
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

package app.folio.reader;
public class P4Native {
    public static native long open(String path,boolean nano,int threads);
    public static native float[] generate(long id,int voice,String text,int lane,int width);
    public static native void close(long id);
}

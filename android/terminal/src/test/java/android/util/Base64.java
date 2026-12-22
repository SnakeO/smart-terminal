package android.util;

/** Unit tests run against a stub android.jar; this stands in for the real decoder. */
public class Base64 {
    public static byte[] decode(String s, int flags) {
        return java.util.Base64.getDecoder().decode(s.replaceAll("\\s", ""));
    }
}

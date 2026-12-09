package app.morphe.extension.twitter.core;

import java.io.*;
import java.nio.file.*;
import java.util.*;

public class PikoCore {
    static native void nInit(String dbPath);
    static native void nSetScreen(int kind, String profileHandle, long profileId);
    static native void nSetOpenPosts(String csv);
    static native void nUpdateConfig(String json);
    static native byte[] nPreParse(byte[] body, int length);
    static native int nVerdict(String entryId);
    static native String nCountryOf(String handle);
    static native String nFlagFor(String country);
    static native String nRegionKind(String country);
    static native boolean nStorePutFromCloud(String handle, String country, boolean accurate);

    public static void run(String dir, String db) throws Exception {
        System.loadLibrary("piko_core");
        nInit(db);
        PrintStream out = new PrintStream(new FileOutputStream(dir + "/result.txt"), true, "UTF-8");
        BufferedReader r = new BufferedReader(new InputStreamReader(new FileInputStream(dir + "/manifest.txt"), "UTF-8"));
        String line, stem = null, cfg = null, lastCfg = null;
        List<String> ids = new ArrayList<>(), hs = new ArrayList<>();
        String[] scr = null;
        while ((line = r.readLine()) != null) {
            String[] f = line.split("\t", -1);
            switch (f[0]) {
                case "C": stem = f[1]; ids.clear(); hs.clear(); break;
                case "G": cfg = f[1]; break;
                case "P": nStorePutFromCloud(f[1], f[2], f[3].equals("1")); break;
                case "S": scr = f; break;
                case "I": ids.add(f[1]); break;
                case "H": hs.add(f[1]); break;
                case "E": {
                    if (!cfg.equals(lastCfg)) { nUpdateConfig(cfg); lastCfg = cfg; }
                    nSetScreen(Integer.parseInt(scr[1]), scr[2].isEmpty() ? null : scr[2], Long.parseLong(scr[3]));
                    nSetOpenPosts(scr[4].equals("0") ? "" : scr[4]);
                    byte[] body = Files.readAllBytes(Paths.get(dir, "bodies", stem + ".body"));
                    long t0 = System.nanoTime();
                    byte[] fx = nPreParse(body, body.length);
                    StringBuilder hid = new StringBuilder();
                    for (String id : ids) if (nVerdict(id) == 1) hid.append(id).append(',');
                    long us = (System.nanoTime() - t0) / 1000;
                    out.println("C\t" + stem + "\t" + us);
                    out.println("X\t" + hid);
                    out.println("F\t" + (fx == null ? "" : new String(fx, "UTF-8").replace('\n', ' ')));
                    for (String h : hs) {
                        String c = nCountryOf(h);
                        if (c != null && !c.isEmpty()) out.println("H\t" + h + "\t" + c + "\t" + nFlagFor(c) + "\t" + nRegionKind(c));
                    }
                    nSetScreen(0, null, 0); nSetOpenPosts("");
                    break;
                }
            }
        }
        out.println("DONE");
    }
}

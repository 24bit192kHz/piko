package app.piko.jnicheck;

import android.app.Instrumentation;
import android.os.Bundle;
import java.io.File;
import java.nio.file.*;

public class Runner extends Instrumentation {
    @Override public void onCreate(Bundle b) { super.onCreate(b); start(); }
    @Override public void onStart() {
        Bundle res = new Bundle();
        try {
            String ext = getContext().getExternalFilesDir(null).getPath();
            File st = new File(getContext().getFilesDir(), "store");
            st.mkdirs();
            for (String n : new String[]{"piko_countries.db", "piko_countries.db-wal", "piko_countries.db-shm"}) {
                Path s = Paths.get(ext, "store", n);
                if (Files.exists(s)) Files.copy(s, new File(st, n).toPath(), StandardCopyOption.REPLACE_EXISTING);
            }
            res.putString("abi", android.os.Build.SUPPORTED_ABIS[0] + " lib=" + getContext().getApplicationInfo().nativeLibraryDir);
            app.morphe.extension.twitter.core.PikoCore.run(ext, new File(st, "piko_countries.db").getPath());
            res.putString("ok", "done");
            finish(0, res);
        } catch (Throwable t) {
            res.putString("err", android.util.Log.getStackTraceString(t));
            finish(1, res);
        }
    }
}

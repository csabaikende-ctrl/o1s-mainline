package org.o1s.linuxhelper;

import android.content.Context;
import android.os.PowerManager;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

/**
 * The privileged half of the app. Two implementations share one helper
 * script: the ROM's o1s_linux_helper init service (no root needed) or the
 * same script run through su.
 */
abstract class Backend {
    static final String DATA_DIR = "/data/o1s-linux";
    static final String INCOMING = DATA_DIR + "/incoming";

    /** Commands the helper accepts; anything else is never sent. */
    static final Set<String> COMMANDS = new HashSet<>(Arrays.asList(
            "status", "backup", "flash-kernel", "restore", "install-rootfs",
            "grow-rootfs", "remove-rootfs", "check-boot", "clean-incoming", "set-account"));

    abstract String label();

    /** Runs one helper command and returns its full output. */
    abstract String run(String cmd, String arg, long timeoutMs) throws IOException;

    /** Opens a file in /data/o1s-linux/incoming for writing a staged image. */
    abstract OutputStream openIncoming(String name) throws IOException;

    /** Reboots into the recovery slot, where the Linux kernel lives. */
    abstract void rebootToLinux() throws IOException;

    static void checkCommand(String cmd, String arg) {
        if (!COMMANDS.contains(cmd)) throw new IllegalArgumentException("bad command " + cmd);
        if (arg != null && !arg.matches("[0-9]{1,3}"))
            throw new IllegalArgumentException("bad argument");
    }

    static String getprop(String key) {
        try {
            Process p = new ProcessBuilder("getprop", key).redirectErrorStream(true).start();
            String out = readAll(p.getInputStream()).trim();
            p.waitFor();
            return out;
        } catch (IOException | InterruptedException e) {
            return "";
        }
    }

    static String readAll(InputStream in) throws IOException {
        StringBuilder sb = new StringBuilder();
        try (BufferedReader r = new BufferedReader(new InputStreamReader(in, StandardCharsets.UTF_8))) {
            String line;
            while ((line = r.readLine()) != null) sb.append(line).append('\n');
        }
        return sb.toString();
    }

    // ------------------------------------------------------------------ ROM

    /** Miku-Picked UI builds that ship the o1s_linux_helper service. */
    static final class Rom extends Backend {
        private final Context ctx;
        private long lastId;

        Rom(Context ctx) {
            this.ctx = ctx;
        }

        @Override
        String label() {
            return "Miku-Picked UI helper";
        }

        private static void setprop(String key, String value) throws IOException {
            try {
                Class<?> sp = Class.forName("android.os.SystemProperties");
                Method set = sp.getMethod("set", String.class, String.class);
                set.invoke(null, key, value);
            } catch (ReflectiveOperationException e) {
                throw new IOException("cannot reach the ROM helper: " + e.getCause(), e);
            }
        }

        @Override
        synchronized String run(String cmd, String arg, long timeoutMs) throws IOException {
            checkCommand(cmd, arg);
            long id = (System.currentTimeMillis() / 1000) % 1000000000L;
            if (id <= lastId) id = lastId + 1;
            lastId = id;
            setprop("sys.o1s.linux.req", id + " " + cmd + (arg != null ? " " + arg : ""));
            String want = id + " ";
            long end = System.currentTimeMillis() + timeoutMs;
            while (!getprop("sys.o1s.linux.done").startsWith(want)) {
                if (System.currentTimeMillis() > end)
                    throw new IOException("the ROM helper did not answer in time");
                try {
                    Thread.sleep(250);
                } catch (InterruptedException e) {
                    throw new IOException("interrupted");
                }
            }
            try (InputStream in = new FileInputStream(DATA_DIR + "/result.txt")) {
                return readAll(in);
            }
        }

        @Override
        OutputStream openIncoming(String name) throws IOException {
            File f = new File(INCOMING, name);
            FileOutputStream out = new FileOutputStream(f);
            // The helper runs as root without DAC override; let it read the file.
            if (!f.setReadable(true, false)) {
                out.close();
                throw new IOException("cannot make " + f + " readable for the helper");
            }
            return out;
        }

        @Override
        void rebootToLinux() throws IOException {
            PowerManager pm = ctx.getSystemService(PowerManager.class);
            try {
                pm.reboot("recovery");
            } catch (SecurityException e) {
                throw new IOException("reboot permission missing: " + e.getMessage());
            }
        }
    }

    // ----------------------------------------------------------------- root

    /** Any ROM with a working su (Magisk, KernelSU, ...). */
    static final class Root extends Backend {
        private final String helper;

        Root(String helperPath) {
            this.helper = helperPath;
        }

        @Override
        String label() {
            return "Root (su)";
        }

        /** True if a su binary exists; does not ask for permission. */
        static boolean suPresent() {
            for (String d : new String[] {"/system/bin", "/system/xbin", "/sbin", "/su/bin",
                    "/debug_ramdisk", "/data/adb/ksu/bin", "/data/adb/magisk"}) {
                if (new File(d, "su").exists()) return true;
            }
            try {
                Process p = new ProcessBuilder("sh", "-c", "command -v su").start();
                boolean found = !readAll(p.getInputStream()).trim().isEmpty();
                p.waitFor();
                return found;
            } catch (IOException | InterruptedException e) {
                return false;
            }
        }

        /** Asks the root manager for access (may show its prompt). */
        static boolean suGranted() {
            try {
                Process p = new ProcessBuilder("su", "-c", "id -u").redirectErrorStream(true).start();
                String[] lines = readAll(p.getInputStream()).trim().split("\n");
                return p.waitFor() == 0 && lines[lines.length - 1].trim().equals("0");
            } catch (IOException | InterruptedException e) {
                return false;
            }
        }

        private static String su(String command, long timeoutMs) throws IOException {
            Process p = new ProcessBuilder("su", "-c", command).redirectErrorStream(true).start();
            final StringBuilder sb = new StringBuilder();
            Thread reader = new Thread(() -> {
                try {
                    sb.append(readAll(p.getInputStream()));
                } catch (IOException ignored) {
                }
            });
            reader.start();
            try {
                if (!p.waitFor(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS)) {
                    p.destroy();
                    throw new IOException("root command timed out");
                }
                reader.join(2000);
            } catch (InterruptedException e) {
                throw new IOException("interrupted");
            }
            return sb.toString();
        }

        @Override
        String run(String cmd, String arg, long timeoutMs) throws IOException {
            checkCommand(cmd, arg);
            return su("sh '" + helper + "' " + cmd + (arg != null ? " " + arg : ""), timeoutMs);
        }

        @Override
        OutputStream openIncoming(String name) throws IOException {
            if (!name.matches("[a-z]+\\.img|account\\.conf")) throw new IllegalArgumentException("bad name");
            final Process p = new ProcessBuilder("su", "-c",
                    "mkdir -p " + INCOMING + " && cat > " + INCOMING + "/" + name)
                    .redirectErrorStream(true).start();
            final OutputStream out = p.getOutputStream();
            return new OutputStream() {
                @Override
                public void write(int b) throws IOException {
                    out.write(b);
                }

                @Override
                public void write(byte[] b, int off, int len) throws IOException {
                    out.write(b, off, len);
                }

                @Override
                public void close() throws IOException {
                    out.close();
                    String msg = readAll(p.getInputStream()).trim();
                    try {
                        if (p.waitFor() != 0) throw new IOException("staging failed: " + msg);
                    } catch (InterruptedException e) {
                        throw new IOException("interrupted");
                    }
                }
            };
        }

        @Override
        void rebootToLinux() throws IOException {
            su("svc power reboot recovery || reboot recovery", 15000);
        }
    }
}

import java.io.*;
import java.nio.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.zip.CRC32;

/**
 * patch IN OUT LIST: copies an APK and changes bytes inside its uncompressed dex files,
 *   optionally injecting an extra.dex as classes.dex and shifting stock classes*.dex by +1.
 * which APK LIST: prints "changed", "stock" or "other" for those dex files.
 * status APK: prints how Android would run the APK's code.
 */
public class Tool {
    static class Dex {
        String name, before, after;
        List<String[]> edits = new ArrayList<>();
        int central, local, data, size;
    }

    static class PatchSpec {
        String injectFile, injectSha;
        List<Dex> dexes = new ArrayList<>();
    }

    static class ZipEntryInfo {
        String name;
        int versionMadeBy, versionNeeded, flags, method, modTime, modDate;
        int crc, compSize, uncompSize, internalAttr, externalAttr;
        long localOffset, dataOffset;
        byte[] extra, comment;
    }

    static PatchSpec read(String list) throws IOException {
        PatchSpec spec = new PatchSpec();
        for (String line : Files.readAllLines(Paths.get(list))) {
            String trimmed = line.trim();
            if (trimmed.isEmpty()) continue;
            String[] w = trimmed.split("\\s+");
            if (w[0].equals("inject")) {
                if (w.length != 3) throw bad("bad inject line");
                spec.injectFile = w[1];
                spec.injectSha = w[2];
            } else if (w[0].equals("dex")) {
                Dex d = new Dex();
                d.name = w[1]; d.before = w[2]; d.after = w[3];
                spec.dexes.add(d);
            } else if (w.length == 3) {
                spec.dexes.get(spec.dexes.size() - 1).edits.add(w);
            }
        }
        return spec;
    }

    static IOException bad(String why) { return new IOException(why); }

    static String shiftDexName(String name) {
        if (name.equals("classes.dex")) return "classes2.dex";
        if (name.startsWith("classes") && name.endsWith(".dex")) {
            String num = name.substring(7, name.length() - 4);
            if (!num.isEmpty()) {
                try {
                    int n = Integer.parseInt(num);
                    if (n >= 2) return "classes" + (n + 1) + ".dex";
                } catch (NumberFormatException ignored) {}
            }
        }
        return name;
    }

    static List<ZipEntryInfo> parseZipFile(RandomAccessFile raf) throws IOException {
        long fileLen = raf.length();
        int searchLen = (int) Math.min(fileLen, 65557L);
        byte[] tail = new byte[searchLen];
        raf.seek(fileLen - searchLen);
        raf.readFully(tail);
        ByteBuffer tb = ByteBuffer.wrap(tail).order(ByteOrder.LITTLE_ENDIAN);
        int end = searchLen - 22;
        while (end >= 0 && !(tb.getInt(end) == 0x06054b50
                && end + 22 + (tb.getShort(end + 20) & 0xffff) == searchLen)) end--;
        if (end < 0) throw bad("no end record");
        int count = tb.getShort(end + 10) & 0xffff;
        int cdSize = tb.getInt(end + 12);
        long cdOff = tb.getInt(end + 16) & 0xffffffffL;
        byte[] cdBuf = new byte[cdSize];
        raf.seek(cdOff);
        raf.readFully(cdBuf);
        ByteBuffer cd = ByteBuffer.wrap(cdBuf).order(ByteOrder.LITTLE_ENDIAN);

        byte[] lhBuf = new byte[30];
        ByteBuffer lh = ByteBuffer.wrap(lhBuf).order(ByteOrder.LITTLE_ENDIAN);
        List<ZipEntryInfo> entries = new ArrayList<>(count);
        int at = 0;
        for (int n = 0; n < count; n++) {
            if (cd.getInt(at) != 0x02014b50) throw bad("broken file list");
            ZipEntryInfo e = new ZipEntryInfo();
            e.versionMadeBy = cd.getShort(at + 4) & 0xffff;
            e.versionNeeded = cd.getShort(at + 6) & 0xffff;
            e.flags = cd.getShort(at + 8) & 0xffff;
            e.method = cd.getShort(at + 10) & 0xffff;
            e.modTime = cd.getShort(at + 12) & 0xffff;
            e.modDate = cd.getShort(at + 14) & 0xffff;
            e.crc = cd.getInt(at + 16);
            e.compSize = cd.getInt(at + 20);
            e.uncompSize = cd.getInt(at + 24);
            int nameLen = cd.getShort(at + 28) & 0xffff;
            int extraLen = cd.getShort(at + 30) & 0xffff;
            int commentLen = cd.getShort(at + 32) & 0xffff;
            e.internalAttr = cd.getShort(at + 36) & 0xffff;
            e.externalAttr = cd.getInt(at + 38);
            e.localOffset = cd.getInt(at + 42) & 0xffffffffL;
            byte[] nameBytes = new byte[nameLen];
            cd.position(at + 46);
            cd.get(nameBytes);
            e.name = new String(nameBytes, StandardCharsets.UTF_8);
            e.extra = new byte[extraLen];
            if (extraLen > 0) cd.get(e.extra);
            e.comment = new byte[commentLen];
            if (commentLen > 0) cd.get(e.comment);

            raf.seek(e.localOffset);
            raf.readFully(lhBuf);
            if (lh.getInt(0) != 0x04034b50) throw bad("broken entry " + e.name);
            int localNameLen = lh.getShort(26) & 0xffff;
            int localExtraLen = lh.getShort(28) & 0xffff;
            e.dataOffset = e.localOffset + 30L + localNameLen + localExtraLen;
            entries.add(e);
            at += 46 + nameLen + extraLen + commentLen;
        }
        return entries;
    }

    static void locate(ByteBuffer zip, List<Dex> list) throws IOException {
        int end = zip.capacity() - 22;
        while (end >= 0 && !(zip.getInt(end) == 0x06054b50
                && end + 22 + (zip.getShort(end + 20) & 0xffff) == zip.capacity())) end--;
        if (end < 0) throw bad("no end record");
        int at = zip.getInt(end + 16);
        for (int n = zip.getShort(end + 10) & 0xffff; n > 0; n--) {
            if (zip.getInt(at) != 0x02014b50) throw bad("broken file list");
            int nameLength = zip.getShort(at + 28) & 0xffff;
            byte[] name = new byte[nameLength];
            zip.position(at + 46);
            zip.get(name);
            for (Dex d : list) {
                if (!d.name.equals(new String(name, StandardCharsets.UTF_8))) continue;
                if (zip.getShort(at + 10) != 0) throw bad(d.name + " is compressed");
                if ((zip.getShort(at + 8) & 8) != 0) throw bad(d.name + " has a data descriptor");
                d.central = at;
                d.local = zip.getInt(at + 42);
                d.size = zip.getInt(at + 24);
                if (zip.getInt(d.local) != 0x04034b50) throw bad("broken entry " + d.name);
                d.data = d.local + 30 + (zip.getShort(d.local + 26) & 0xffff) + (zip.getShort(d.local + 28) & 0xffff);
            }
            at += 46 + nameLength + (zip.getShort(at + 30) & 0xffff) + (zip.getShort(at + 32) & 0xffff);
        }
        for (Dex d : list) if (d.size == 0) throw bad("no " + d.name);
    }

    static byte[] hex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(s.substring(2 * i, 2 * i + 2), 16);
        return b;
    }

    static String sha(byte[] b, int off, int len) throws Exception {
        MessageDigest m = MessageDigest.getInstance("SHA-256");
        m.update(b, off, len);
        StringBuilder s = new StringBuilder();
        for (byte x : m.digest()) s.append(String.format("%02x", x));
        return s.toString();
    }

    static String sha(byte[] b, Dex d) throws Exception {
        return sha(b, d.data, d.size);
    }

    static String shaFile(RandomAccessFile raf, long off, int len) throws Exception {
        MessageDigest m = MessageDigest.getInstance("SHA-256");
        byte[] buf = new byte[65536];
        raf.seek(off);
        int left = len;
        while (left > 0) {
            int n = raf.read(buf, 0, Math.min(buf.length, left));
            if (n <= 0) throw bad("unexpected EOF");
            m.update(buf, 0, n);
            left -= n;
        }
        StringBuilder s = new StringBuilder();
        for (byte x : m.digest()) s.append(String.format("%02x", x));
        return s.toString();
    }

    static String classifyInject(RandomAccessFile raf, List<ZipEntryInfo> entries, PatchSpec spec) throws Exception {
        Map<String, ZipEntryInfo> byName = new HashMap<>();
        for (ZipEntryInfo e : entries) byName.put(e.name, e);

        int stock = 0;
        for (Dex d : spec.dexes) {
            ZipEntryInfo e = byName.get(d.name);
            if (e != null && e.method == 0 && (e.flags & 8) == 0
                    && shaFile(raf, e.dataOffset, e.uncompSize).equals(d.before)) {
                stock++;
            }
        }
        ZipEntryInfo first = byName.get("classes.dex");
        boolean hasInjectedFirst = first != null && first.method == 0 && (first.flags & 8) == 0
                && shaFile(raf, first.dataOffset, first.uncompSize).equals(spec.injectSha);
        if (stock == spec.dexes.size() && !hasInjectedFirst) return "stock";

        if (hasInjectedFirst) {
            int changed = 0;
            for (Dex d : spec.dexes) {
                ZipEntryInfo e = byName.get(shiftDexName(d.name));
                if (e != null && e.method == 0 && (e.flags & 8) == 0
                        && shaFile(raf, e.dataOffset, e.uncompSize).equals(d.after)) {
                    changed++;
                }
            }
            if (changed == spec.dexes.size()) return "changed";
        }
        return "other";
    }

    static int alignmentFor(String name, int method) {
        if (method != 0) return 1;
        if (name.endsWith(".so")) return 4096;
        if (name.endsWith(".dex") || name.endsWith(".arsc")) return 4;
        return 4;
    }

    static void putShortLE(ByteArrayOutputStream out, int v) {
        out.write(v & 0xff);
        out.write((v >>> 8) & 0xff);
    }

    static void putIntLE(ByteArrayOutputStream out, int v) {
        out.write(v & 0xff);
        out.write((v >>> 8) & 0xff);
        out.write((v >>> 16) & 0xff);
        out.write((v >>> 24) & 0xff);
    }

    static void writeInjectedApk(RandomAccessFile inRaf, List<ZipEntryInfo> entries, PatchSpec spec,
                                 byte[] extraDex, Path outPath) throws Exception {
        Map<String, Dex> dexByName = new HashMap<>();
        for (Dex d : spec.dexes) dexByName.put(d.name, d);

        ByteArrayOutputStream cd = new ByteArrayOutputStream();
        byte[] copyBuf = new byte[65536];
        int entryCount = 0;
        long pos = 0;

        try (OutputStream out = new BufferedOutputStream(Files.newOutputStream(outPath), 65536)) {
            // 1. Write extra.dex as classes.dex (STORED, 4-byte aligned)
            CRC32 extraCrc = new CRC32();
            extraCrc.update(extraDex);
            int extraCrcVal = (int) extraCrc.getValue();
            ZipEntryInfo refTime = entries.isEmpty() ? null : entries.get(0);
            int modTime = refTime != null ? refTime.modTime : 0;
            int modDate = refTime != null ? refTime.modDate : 0x5421;
            pos = writeEntryBytes(out, cd, pos, "classes.dex", 20, 20, 0, 0,
                    modTime, modDate, extraCrcVal, extraDex.length, extraDex.length,
                    0, 0, new byte[0], new byte[0], extraDex);
            entryCount++;

            // 2. Stream all stock entries, shifting classes*.dex by +1 and patching target dexes
            for (ZipEntryInfo e : entries) {
                String outName = shiftDexName(e.name);
                int flags = e.flags & ~8; // Sizes are written in local header; no data descriptor.

                Dex d = dexByName.get(e.name);
                if (d != null) {
                    if (e.method != 0) throw bad(d.name + " is compressed");
                    if ((e.flags & 8) != 0) throw bad(d.name + " has a data descriptor");
                    byte[] patched = new byte[e.uncompSize];
                    inRaf.seek(e.dataOffset);
                    inRaf.readFully(patched);
                    for (String[] ed : d.edits) {
                        int at = Integer.parseInt(ed[0]);
                        byte[] from = hex(ed[1]), to = hex(ed[2]);
                        if (from.length != to.length || !Arrays.equals(from, Arrays.copyOfRange(patched, at, at + from.length)))
                            throw bad("unexpected bytes in " + d.name);
                        System.arraycopy(to, 0, patched, at, to.length);
                    }
                    if (!sha(patched, 0, patched.length).equals(d.after))
                        throw bad("wrong result in " + d.name);
                    CRC32 c = new CRC32();
                    c.update(patched);
                    pos = writeEntryBytes(out, cd, pos, outName, e.versionMadeBy, e.versionNeeded,
                            flags, 0, e.modTime, e.modDate, (int) c.getValue(),
                            patched.length, patched.length, e.internalAttr, e.externalAttr,
                            e.extra, e.comment, patched);
                } else {
                    int dataLen = e.method == 0 ? e.uncompSize : e.compSize;
                    pos = writeEntryStream(out, cd, pos, outName, e.versionMadeBy, e.versionNeeded,
                            flags, e.method, e.modTime, e.modDate, e.crc, e.compSize, e.uncompSize,
                            e.internalAttr, e.externalAttr, e.extra, e.comment,
                            inRaf, e.dataOffset, dataLen, copyBuf);
                }
                entryCount++;
            }

            // 3. Central directory + EOCD
            byte[] cdBytes = cd.toByteArray();
            long cdOffset = pos;
            out.write(cdBytes);
            ByteArrayOutputStream eocd = new ByteArrayOutputStream(22);
            putIntLE(eocd, 0x06054b50);
            putShortLE(eocd, 0);
            putShortLE(eocd, 0);
            putShortLE(eocd, entryCount);
            putShortLE(eocd, entryCount);
            putIntLE(eocd, cdBytes.length);
            putIntLE(eocd, (int) cdOffset);
            putShortLE(eocd, 0);
            out.write(eocd.toByteArray());
        }
    }

    static byte[] buildLocalHeader(long pos, String name, int versionNeeded, int flags, int method,
                                   int modTime, int modDate, int crc, int compSize, int uncompSize) throws IOException {
        byte[] nameBytes = name.getBytes(StandardCharsets.UTF_8);
        int align = alignmentFor(name, method);
        int pad = 0;
        if (align > 1) {
            int rem = (int) ((pos + 30 + nameBytes.length) % align);
            if (rem != 0) pad = align - rem;
        }
        ByteArrayOutputStream lh = new ByteArrayOutputStream(30 + nameBytes.length + pad);
        putIntLE(lh, 0x04034b50);
        putShortLE(lh, versionNeeded);
        putShortLE(lh, flags);
        putShortLE(lh, method);
        putShortLE(lh, modTime);
        putShortLE(lh, modDate);
        putIntLE(lh, crc);
        putIntLE(lh, compSize);
        putIntLE(lh, uncompSize);
        putShortLE(lh, nameBytes.length);
        putShortLE(lh, pad);
        lh.write(nameBytes);
        for (int i = 0; i < pad; i++) lh.write(0);
        return lh.toByteArray();
    }

    static void appendCd(ByteArrayOutputStream cd, long pos, String name, int versionMadeBy,
                         int versionNeeded, int flags, int method, int modTime, int modDate,
                         int crc, int compSize, int uncompSize, int internalAttr, int externalAttr,
                         byte[] cdExtra, byte[] comment) throws IOException {
        byte[] nameBytes = name.getBytes(StandardCharsets.UTF_8);
        putIntLE(cd, 0x02014b50);
        putShortLE(cd, versionMadeBy);
        putShortLE(cd, versionNeeded);
        putShortLE(cd, flags);
        putShortLE(cd, method);
        putShortLE(cd, modTime);
        putShortLE(cd, modDate);
        putIntLE(cd, crc);
        putIntLE(cd, compSize);
        putIntLE(cd, uncompSize);
        putShortLE(cd, nameBytes.length);
        putShortLE(cd, cdExtra.length);
        putShortLE(cd, comment.length);
        putShortLE(cd, 0);
        putShortLE(cd, internalAttr);
        putIntLE(cd, externalAttr);
        putIntLE(cd, (int) pos);
        cd.write(nameBytes);
        cd.write(cdExtra);
        cd.write(comment);
    }

    static long writeEntryBytes(OutputStream out, ByteArrayOutputStream cd, long pos,
                                String name, int versionMadeBy, int versionNeeded,
                                int flags, int method, int modTime, int modDate,
                                int crc, int compSize, int uncompSize,
                                int internalAttr, int externalAttr,
                                byte[] cdExtra, byte[] comment, byte[] data) throws IOException {
        byte[] lhBytes = buildLocalHeader(pos, name, versionNeeded, flags, method,
                modTime, modDate, crc, compSize, uncompSize);
        out.write(lhBytes);
        out.write(data);
        appendCd(cd, pos, name, versionMadeBy, versionNeeded, flags, method, modTime, modDate,
                crc, compSize, uncompSize, internalAttr, externalAttr, cdExtra, comment);
        return pos + lhBytes.length + data.length;
    }

    static long writeEntryStream(OutputStream out, ByteArrayOutputStream cd, long pos,
                                 String name, int versionMadeBy, int versionNeeded,
                                 int flags, int method, int modTime, int modDate,
                                 int crc, int compSize, int uncompSize,
                                 int internalAttr, int externalAttr,
                                 byte[] cdExtra, byte[] comment,
                                 RandomAccessFile inRaf, long dataOff, int dataLen, byte[] buf) throws IOException {
        byte[] lhBytes = buildLocalHeader(pos, name, versionNeeded, flags, method,
                modTime, modDate, crc, compSize, uncompSize);
        out.write(lhBytes);
        inRaf.seek(dataOff);
        int left = dataLen;
        while (left > 0) {
            int n = inRaf.read(buf, 0, Math.min(buf.length, left));
            if (n <= 0) throw bad("unexpected EOF copying " + name);
            out.write(buf, 0, n);
            left -= n;
        }
        appendCd(cd, pos, name, versionMadeBy, versionNeeded, flags, method, modTime, modDate,
                crc, compSize, uncompSize, internalAttr, externalAttr, cdExtra, comment);
        return pos + lhBytes.length + dataLen;
    }

    /** Older Android has getDexFileStatus; Android 17 has only getDexFileOptimizationInfo. */
    static String status(String apk) throws Exception {
        Class<?> dex = Class.forName("dalvik.system.DexFile");
        try {
            Object info = dex.getMethod("getDexFileOptimizationInfo", String.class, String.class)
                    .invoke(null, apk, "arm64");
            return "[status=" + info.getClass().getMethod("getStatus").invoke(info)
                    + "] [reason=" + info.getClass().getMethod("getReason").invoke(info) + "]";
        } catch (NoSuchMethodException e) {
            try {
                return (String) dex.getMethod("getDexFileStatus", String.class, String.class)
                        .invoke(null, apk, "arm64");
            } catch (NoSuchMethodException e2) {
                StringBuilder names = new StringBuilder();
                for (java.lang.reflect.Method m : dex.getDeclaredMethods()) names.append(' ').append(m.getName());
                throw bad("this Android has neither status method, only:" + names);
            }
        }
    }

    public static void main(String[] a) throws Exception {
        try {
            if (a[0].equals("status")) {
                System.out.println(status(a[1]));
                return;
            }
            String listPath = a[a.length - 1];
            PatchSpec spec = read(listPath);

            if (spec.injectFile != null) {
                try (RandomAccessFile inRaf = new RandomAccessFile(a[1], "r")) {
                    List<ZipEntryInfo> entries = parseZipFile(inRaf);
                    String kind = classifyInject(inRaf, entries, spec);
                    if (a[0].equals("which")) {
                        System.out.println(kind);
                        return;
                    }
                    if (!kind.equals("stock")) throw bad("this System UI's code is " + kind + ", not stock");
                    Path extraPath = Paths.get(listPath).toAbsolutePath().getParent().resolve(spec.injectFile);
                    byte[] extraDex = Files.readAllBytes(extraPath);
                    if (!sha(extraDex, 0, extraDex.length).equals(spec.injectSha))
                        throw bad("unexpected " + spec.injectFile);
                    Path outPath = Paths.get(a[2]);
                    writeInjectedApk(inRaf, entries, spec, extraDex, outPath);
                }
                try (RandomAccessFile outRaf = new RandomAccessFile(a[2], "r")) {
                    List<ZipEntryInfo> outEntries = parseZipFile(outRaf);
                    if (!classifyInject(outRaf, outEntries, spec).equals("changed"))
                        throw bad("patched apk verification failed");
                }
                System.out.println("patched");
                return;
            }

            byte[] apk = Files.readAllBytes(Paths.get(a[1]));
            ByteBuffer zip = ByteBuffer.wrap(apk).order(ByteOrder.LITTLE_ENDIAN);
            List<Dex> list = spec.dexes;
            locate(zip, list);
            int stock = 0, changed = 0;
            for (Dex d : list) {
                String sum = sha(apk, d);
                if (sum.equals(d.before)) stock++;
                if (sum.equals(d.after)) changed++;
            }
            String kind = stock == list.size() ? "stock" : changed == list.size() ? "changed" : "other";
            if (a[0].equals("which")) {
                System.out.println(kind);
                return;
            }
            if (!kind.equals("stock")) throw bad("this System UI's code is " + kind + ", not stock");
            for (Dex d : list) {
                for (String[] e : d.edits) {
                    int at = d.data + Integer.parseInt(e[0]);
                    byte[] from = hex(e[1]), to = hex(e[2]);
                    if (from.length != to.length || !Arrays.equals(from, Arrays.copyOfRange(apk, at, at + from.length)))
                        throw bad("unexpected bytes in " + d.name);
                    System.arraycopy(to, 0, apk, at, to.length);
                }
                if (!sha(apk, d).equals(d.after)) throw bad("wrong result in " + d.name);
                CRC32 crc = new CRC32();
                crc.update(apk, d.data, d.size);
                zip.putInt(d.local + 14, (int) crc.getValue());
                zip.putInt(d.central + 16, (int) crc.getValue());
            }
            Files.write(Paths.get(a[2]), apk);
            System.out.println("patched");
        } catch (Throwable t) {
            System.out.println("error: " + (t.getCause() != null ? t.getCause() : t).toString());
            System.exit(1);
        }
    }
}

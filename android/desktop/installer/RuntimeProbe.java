import java.io.PrintWriter;
import java.lang.module.ModuleFinder;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.Charset;
import java.nio.file.Path;
import java.security.KeyPairGenerator;
import java.security.spec.ECGenParameterSpec;
import java.time.DayOfWeek;
import java.time.Duration;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.time.temporal.TemporalAdjusters;
import java.util.List;
import java.util.Locale;
import java.util.TreeSet;
import java.util.concurrent.Callable;
import java.util.stream.Collectors;

/**
 * Runs on the installed app's own Java runtime (check-installer.ps1 starts it through a copy of Leash.exe) and tries what a
 * missing jlink module would break silently. Not part of the app.
 *
 * Arguments: the report file, then the modules jdeps found the app to need, separated by commas.
 */
public class RuntimeProbe {
    private static boolean failed;

    public static void main(String[] args) throws Exception {
        try (PrintWriter out = new PrintWriter(Path.of(args[0]).toFile(), "UTF-8")) {
            var present = ModuleFinder.ofSystem().findAll().stream()
                .map(m -> m.descriptor().name()).collect(Collectors.toCollection(TreeSet::new));
            out.println("modules: " + String.join(" ", present));
            check(out, "every module jdeps asks for", () -> {
                var missing = new TreeSet<>(List.of(args[1].split(",")));
                missing.removeAll(present);
                return expect(missing.isEmpty(), "missing " + missing);
            });
            check(out, "elliptic curve keys", () -> {
                var generator = KeyPairGenerator.getInstance("EC");
                generator.initialize(new ECGenParameterSpec("secp256r1"));
                return generator.generateKeyPair().getPublic().getAlgorithm();
            });
            check(out, "HTTPS", () -> {
                var client = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(30)).build();
                var request = HttpRequest.newBuilder(URI.create("https://github.com")).timeout(Duration.ofSeconds(30)).build();
                var session = client.send(request, HttpResponse.BodyHandlers.discarding()).sslSession().orElseThrow();
                return session.getProtocol() + " " + session.getCipherSuite();
            });
            check(out, "Chinese weekday", () -> {
                var monday = LocalDate.of(2026, 1, 1).with(TemporalAdjusters.next(DayOfWeek.MONDAY));
                var word = DateTimeFormatter.ofPattern("EEE", Locale.SIMPLIFIED_CHINESE).format(monday);
                return expect(word.equals("周一"), word);
            });
            check(out, "GB18030", () -> Charset.forName("GB18030").name());
            check(out, "sun.misc.Unsafe", () -> Class.forName("sun.misc.Unsafe").getName());
            check(out, "Java Access Bridge", () -> expect(present.contains("jdk.accessibility"), "jdk.accessibility"));
        }
        System.exit(failed ? 1 : 0);
    }

    private static String expect(boolean ok, String detail) {
        if (!ok) throw new IllegalStateException(detail);
        return detail;
    }

    private static void check(PrintWriter out, String name, Callable<String> test) {
        try {
            out.println("ok    " + name + ": " + test.call());
        } catch (Throwable e) {
            failed = true;
            out.println("FAIL  " + name + ": " + e);
        }
    }
}

// Wave 7 task 7I - Android PRoot spike probe (throwaway, not product code).
//
// Runs a fixed probe suite and writes evidence to
//   <filesDir>/probe-report.json
//   <externalFilesDir>/probe-report.json   (adb-pullable)
// No binary (PRoot / rootfs / dsh runtime) is shipped in the repository: PRoot
// ELFs come from jniLibs (fetch-exec.sh), rootfs + runtime are pushed to the
// app's external files dir by run-probe.ps1.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

void main() => runApp(const ProbeApp());

const int kProbePort = 1236;
const String kRuntimeName = 'deepseek-harness-sdk-runtime-linux-x64';

class ProbeApp extends StatelessWidget {
  const ProbeApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'legado probe',
        home: const ProbePage(),
      );
}

class ProbePage extends StatefulWidget {
  const ProbePage({super.key});
  @override
  State<ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<ProbePage> {
  final List<String> _log = <String>[];
  String _status = 'idle';
  String _summary = '';
  bool _running = false;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (!_running) _start();
    });
  }

  void _say(String s) {
    // ignore: avoid_print
    print('PROBE| $s');
    if (!mounted) return;
    setState(() {
      _log.add(s);
      if (_log.length > 300) _log.removeAt(0);
    });
  }

  Future<void> _start() async {
    if (_running) return;
    setState(() {
      _running = true;
      _status = 'running';
      _summary = '';
      _log.clear();
    });
    final runner = ProbeRunner(_say);
    Map<String, dynamic> report;
    try {
      report = await runner.run();
    } catch (e, st) {
      report = <String, dynamic>{
        'runAt': DateTime.now().toUtc().toIso8601String(),
        'fatal': '$e',
        'stack': '$st',
        'steps': runner.steps,
      };
      _say('FATAL $e');
    }
    final counts = <String, int>{};
    for (final s in runner.steps) {
      final k = (s['status'] ?? '?').toString();
      counts[k] = (counts[k] ?? 0) + 1;
    }
    _summary = counts.entries.map((MapEntry<String, int> e) => '${e.key}=${e.value}').join(' ');
    _status = report['fatal'] == null ? 'done' : 'fatal';
    _say('SUMMARY $_status $_summary');
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('legado PRoot probe (7I)')),
        body: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: <Widget>[
                  ElevatedButton(
                    onPressed: _running ? null : _start,
                    child: const Text('RUN'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text('status: $_status  $_summary')),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _log.length,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemBuilder: (BuildContext c, int i) => Text(
                  _log[i],
                  style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                ),
              ),
            ),
          ],
        ),
      );
}

class ProbeRunner {
  ProbeRunner(this._say);
  final void Function(String) _say;
  final List<Map<String, dynamic>> steps = <Map<String, dynamic>>[];

  late String pkg;
  late String filesDir;
  late String nativeLibDir;
  late String extFilesDir;
  late String rootfs;
  late String runtimeInner;

  Map<String, String> get _prootEnv => <String, String>{
        'LD_LIBRARY_PATH': nativeLibDir,
        'PROOT_LOADER': '$nativeLibDir/libprootloader.so',
        'PROOT_TMP_DIR': '$filesDir/proot-tmp',
        'HOME': '/root',
        'PATH': '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin',
        'TERM': 'dumb',
        'LC_ALL': 'C',
      };

  List<String> _proot(List<String> inner) => <String>[
        '-0',
        '-r',
        rootfs,
        '-w',
        '/root',
        '-b',
        '/dev',
        '-b',
        '/proc',
        '-b',
        '/sys',
        '-b',
        '$filesDir/runtime:/opt/dsh',
        ...inner,
      ];

  static String _clip(String s, [int n = 3000]) =>
      s.length <= n ? s : '${s.substring(0, n)}...[+${s.length - n}b]';

  Future<Map<String, dynamic>> _step(
      String id, Future<Map<String, dynamic>> Function() fn) async {
    final sw = Stopwatch()..start();
    _say('STEP $id ...');
    try {
      final detail = await fn();
      final rec = <String, dynamic>{
        'id': id,
        'status': detail.remove('_status') ?? 'pass',
        'ms': sw.elapsedMilliseconds,
        ...detail,
      };
      steps.add(rec);
      _say('STEP $id -> ${rec['status']} ${rec['ms']}ms');
      return rec;
    } catch (e) {
      final rec = <String, dynamic>{
        'id': id,
        'status': 'error',
        'ms': sw.elapsedMilliseconds,
        'error': _clip('$e', 1500),
      };
      steps.add(rec);
      _say('STEP $id -> error: $e');
      return rec;
    }
  }

  Future<Map<String, dynamic>> _run(String exe, List<String> args,
      {Duration timeout = const Duration(seconds: 60),
      Map<String, String>? env}) async {
    final sw = Stopwatch()..start();
    final Process p;
    try {
      p = await Process.start(exe, args, environment: env);
    } catch (e) {
      return <String, dynamic>{
        'exit': -1,
        'spawnError': _clip('$e', 600),
        'ms': sw.elapsedMilliseconds,
      };
    }
    final outF = p.stdout.transform(utf8.decoder).join();
    final errF = p.stderr.transform(utf8.decoder).join();
    var timedOut = false;
    final code = await Future.any<int>(<Future<int>>[
      p.exitCode,
      Future<int>.delayed(timeout, () {
        timedOut = true;
        p.kill(ProcessSignal.sigkill);
        return -999;
      }),
    ]);
    String out = '';
    String err = '';
    try {
      out = await outF.timeout(const Duration(seconds: 5));
    } catch (_) {}
    try {
      err = await errF.timeout(const Duration(seconds: 5));
    } catch (_) {}
    return <String, dynamic>{
      'exit': code,
      'timedOut': timedOut,
      'ms': sw.elapsedMilliseconds,
      'stdout': _clip(out),
      'stderr': _clip(err),
    };
  }

  Future<int> _countFiles(String dir, {int cap = 200000}) async {
    var n = 0;
    try {
      await for (final e in Directory(dir).list(recursive: true, followLinks: false)) {
        n++;
        if (n >= cap) break;
      }
    } catch (_) {}
    return n;
  }

  Future<Map<String, dynamic>> _handshake(int attempt) async {
    final sw = Stopwatch()..start();
    _say('handshake#$attempt start');
    final Process p;
    try {
      p = await Process.start(
        '$nativeLibDir/libproot.so',
        _proot(<String>['/opt/dsh/$kRuntimeName', '--profile', 'sdk']),
        environment: <String, String>{
          ..._prootEnv,
          'DSH_HOME': '/root/.dsh',
          'DSH_TELEMETRY_MODE': 'DISABLED',
        },
        workingDirectory: filesDir,
      );
    } catch (e) {
      return <String, dynamic>{'_status': 'fail', 'spawnError': _clip('$e', 800)};
    }
    final validLines = <String>[];
    final invalidLines = <String>[];
    final stderrBuf = StringBuffer();
    var buf = '';
    var msToResponse = -1;
    dynamic initResult;
    final done = Completer<void>();
    final outSub = p.stdout.transform(utf8.decoder).listen((String chunk) {
      buf += chunk;
      while (buf.contains('\n')) {
        final int i = buf.indexOf('\n');
        final String line = buf.substring(0, i).trimRight();
        buf = buf.substring(i + 1);
        if (line.trim().isEmpty) continue;
        try {
          final dynamic obj = jsonDecode(line);
          validLines.add(_clip(line, 400));
          if (obj is Map && obj['id'] == 1 && !done.isCompleted) {
            msToResponse = sw.elapsedMilliseconds;
            initResult = obj['result'] ?? obj['error'];
            done.complete();
          }
        } catch (_) {
          invalidLines.add(_clip(line, 300));
        }
      }
    });
    final errSub = p.stderr.transform(utf8.decoder).listen(stderrBuf.write);
    try {
      p.stdin.writeln(jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': <String, dynamic>{
          'cwd': '/root',
          'provider': 'deepseek-official',
          'model': 'deepseek-v4-flash',
        },
      }));
      await p.stdin.flush();
    } catch (e) {
      // runtime may have died before reading stdin
    }
    var ok = false;
    try {
      await done.future.timeout(const Duration(seconds: 120));
      ok = true;
    } catch (_) {}
    try {
      p.stdin.writeln(jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'shutdown',
      }));
      await p.stdin.flush();
    } catch (_) {}
    final code = await Future.any<int>(<Future<int>>[
      p.exitCode,
      Future<int>.delayed(const Duration(seconds: 8), () {
        p.kill(ProcessSignal.sigkill);
        return -999;
      }),
    ]);
    try {
      await outSub.cancel();
    } catch (_) {}
    try {
      await errSub.cancel();
    } catch (_) {}
    final stderrText = stderrBuf.toString();
    return <String, dynamic>{
      '_status': ok ? 'pass' : 'fail',
      'attempt': attempt,
      'initializeOk': ok,
      'msToResponse': msToResponse,
      'msTotal': sw.elapsedMilliseconds,
      'exit': code,
      'stdoutValidJsonLines': validLines.length,
      'stdoutInvalidLines': invalidLines.length,
      'invalidSamples': invalidLines.take(5).toList(),
      'validSamples': validLines.take(3).toList(),
      'initResult': _clip(jsonEncode(initResult), 800),
      'stderrBytes': stderrText.length,
      'stderrHead': _clip(stderrText, 1200),
    };
  }

  Future<void> _writeReport(Map<String, dynamic> report) async {
    final text = const JsonEncoder.withIndent('  ').convert(report);
    try {
      await File('$filesDir/probe-report.json').writeAsString(text);
    } catch (e) {
      _say('write internal report failed: $e');
    }
    try {
      await Directory(extFilesDir).create(recursive: true);
      await File('$extFilesDir/probe-report.json').writeAsString(text);
      _say('report written to $extFilesDir/probe-report.json');
    } catch (e) {
      _say('write external report failed: $e');
    }
  }

  Future<Map<String, dynamic>> run() async {
    _say('start ${DateTime.now().toUtc().toIso8601String()}');
    await _step('env.discover', () async {
      final maps = await File('/proc/self/maps').readAsString();
      String? libDir;
      for (final String line in maps.split('\n')) {
        if (line.contains('libflutter.so')) {
          final int idx = line.lastIndexOf('/data');
          if (idx >= 0) {
            final String path = line.substring(idx).trim();
            libDir = path.substring(0, path.lastIndexOf('/'));
            break;
          }
        }
      }
      final String cmdline =
          (await File('/proc/self/cmdline').readAsString()).replaceAll('\u0000', ' ').trim();
      pkg = cmdline.split(' ').first.split(':').first;
      filesDir = '/data/data/$pkg/files';
      extFilesDir = '/storage/emulated/0/Android/data/$pkg/files';
      nativeLibDir = libDir ?? '';
      rootfs = '$filesDir/rootfs';
      runtimeInner = '$filesDir/runtime/$kRuntimeName';
      final props = <String, String>{};
      for (final String k in <String>[
        'ro.product.model',
        'ro.product.cpu.abi',
        'ro.build.version.release',
        'ro.build.version.sdk',
        'ro.build.type',
        'ro.kernel.qemu',
        'ro.build.version.security_patch',
      ]) {
        final r = await _run('/system/bin/getprop', <String>[k],
            timeout: const Duration(seconds: 10));
        props[k] = (r['stdout'] as String).trim();
      }
      _say('pkg=$pkg lib=$nativeLibDir');
      return <String, dynamic>{
        'pkg': pkg,
        'filesDir': filesDir,
        'nativeLibDir': nativeLibDir,
        'extFilesDir': extFilesDir,
        'props': props,
        'nativeLibs': Directory(nativeLibDir)
            .listSync()
            .map((FileSystemEntity e) => e.path.split('/').last)
            .toList()
          ..sort(),
      };
    });

    await _step('prepare.rootfs', () async {
      if (await File('$rootfs/etc/os-release').exists()) {
        return <String, dynamic>{'_status': 'pass', 'skipped': true};
      }
      String? src;
      String probed = '';
      for (final String base in <String>['$filesDir/incoming', '$extFilesDir/incoming']) {
        final String p = '$base/ubuntu-base-24.04.5-base-amd64.tar.gz';
        probed += '$p:${await File(p).exists() ? 'yes' : 'no'}; ';
        if (await File(p).exists()) {
          src = p;
          break;
        }
      }
      if (src == null) {
        return <String, dynamic>{'_status': 'skip', 'reason': 'missing incoming tarball', 'probed': probed};
      }
      await Directory(rootfs).create(recursive: true);
      final r = await _run('/system/bin/sh',
          <String>['-c', 'cd "$rootfs" && /system/bin/tar xzf "$src"'],
          timeout: const Duration(minutes: 6));
      final int files = r['exit'] == 0 ? await _countFiles(rootfs) : 0;
      final bool usable = await File('$rootfs/bin/echo').exists() &&
          await File('$rootfs/etc/os-release').exists();
      final int usableFiles = usable && files == 0 ? await _countFiles(rootfs) : files;
      return <String, dynamic>{
        '_status': r['exit'] == 0
            ? 'pass'
            : (usable ? 'pass-with-warnings' : 'fail'),
        'tarExit': r['exit'],
        'rootfsUsable': usable,
        'files': usableFiles,
        ...r,
      };
    });

    await _step('prepare.runtime', () async {
      if (await File(runtimeInner).exists()) {
        return <String, dynamic>{
          '_status': 'pass',
          'skipped': true,
          'size': await File(runtimeInner).length(),
        };
      }
      String? src;
      for (final String p in <String>[
        '$filesDir/incoming/$kRuntimeName',
        '$filesDir/incoming/runtime/$kRuntimeName',
        '$extFilesDir/incoming/$kRuntimeName',
        '$extFilesDir/incoming/runtime/$kRuntimeName',
      ]) {
        if (await File(p).exists()) {
          src = p;
          break;
        }
      }
      if (src == null) {
        return <String, dynamic>{'_status': 'skip', 'reason': 'missing incoming runtime'};
      }
      await Directory('$filesDir/runtime').create(recursive: true);
      final r = await _run('/system/bin/sh', <String>[
        '-c',
        '/system/bin/cp -f "$src" "$runtimeInner" && /system/bin/chmod 755 "$runtimeInner"',
      ], timeout: const Duration(minutes: 6));
      return <String, dynamic>{
        '_status': r['exit'] == 0 ? 'pass' : 'fail',
        'dstSize': await File(runtimeInner).exists() ? await File(runtimeInner).length() : 0,
        ...r,
      };
    });

    await _step('prepare.misc', () async {
      await Directory('$filesDir/proot-tmp').create(recursive: true);
      await Directory('$rootfs/opt/dsh').create(recursive: true);
      await Directory('$rootfs/root').create(recursive: true);
      await File('$rootfs/etc/resolv.conf')
          .writeAsString('nameserver 8.8.8.8\nnameserver 1.1.1.1\n');
      final r = await _run('$nativeLibDir/libproot.so',
          _proot(<String>[
            '/bin/bash',
            '-c',
            'for c in bash getent curl wget python3 tar gzip; do '
                'command -v \$c || echo "no-\$c"; done'
          ]),
          env: _prootEnv, timeout: const Duration(seconds: 90));
      return <String, dynamic>{'_status': 'pass', 'rootfsTools': r['stdout'], ...r};
    });

    await _step('proot.echo', () async {
      final r = await _run('$nativeLibDir/libproot.so',
          _proot(<String>['/bin/echo', 'hello-from-proot']),
          env: _prootEnv, timeout: const Duration(seconds: 90));
      final bool ok = (r['stdout'] as String).contains('hello-from-proot');
      return <String, dynamic>{'_status': ok ? 'pass' : 'fail', ...r};
    });

    await _step('proot.uname', () async {
      final r = await _run('$nativeLibDir/libproot.so',
          _proot(<String>['/bin/uname', '-a']),
          env: _prootEnv, timeout: const Duration(seconds: 90));
      final bool ok = (r['stdout'] as String).contains('Linux');
      return <String, dynamic>{'_status': ok ? 'pass' : 'fail', ...r};
    });

    await _step('control.exec_from_filesdir', () async {
      final String ts = '$filesDir/exec-ctl.sh';
      await File(ts).writeAsString('#!/system/bin/sh\necho control-exec-ok\n');
      await _run('/system/bin/chmod', <String>['755', ts]);
      final r = await _run(ts, <String>[], timeout: const Duration(seconds: 20));
      return <String, dynamic>{
        '_status': r['exit'] == 0 ? 'exec-allowed' : 'exec-blocked',
        ...r
      };
    });

    await _step('runtime.version', () async {
      if (!await File(runtimeInner).exists()) {
        return <String, dynamic>{'_status': 'skip', 'reason': 'runtime not prepared'};
      }
      final r = await _run(
          '$nativeLibDir/libproot.so',
          _proot(<String>['/opt/dsh/$kRuntimeName', '--version']),
          env: <String, String>{
            ..._prootEnv,
            'DSH_HOME': '/root/.dsh',
            'DSH_TELEMETRY_MODE': 'DISABLED',
          },
          timeout: const Duration(seconds: 150));
      return <String, dynamic>{'_status': r['exit'] == 0 ? 'pass' : 'fail', ...r};
    });

    final List<int> handshakeMs = <int>[];
    for (var i = 1; i <= 3; i++) {
      await _step('handshake.$i', () async {
        if (!await File(runtimeInner).exists()) {
          return <String, dynamic>{'_status': 'skip', 'reason': 'runtime not prepared'};
        }
        final Map<String, dynamic> res = await _handshake(i);
        final dynamic mr = res['msToResponse'];
        if (res['initializeOk'] == true && mr is int && mr >= 0) handshakeMs.add(mr);
        return res;
      });
    }

    await _step('net.loopback', () async {
      ServerSocket server;
      try {
        server = await ServerSocket.bind(InternetAddress.loopbackIPv4, kProbePort);
      } catch (e) {
        return <String, dynamic>{'_status': 'fail', 'reason': 'bind failed: $e'};
      }
      final got = Completer<String>();
      server.listen((Socket s) {
        s.listen((List<int> d) {
          final String text = utf8.decode(d);
          if (!got.isCompleted) got.complete(text);
          s.write('PONG\n');
          s.flush().then((_) => s.destroy()).catchError((Object _) {});
        }, onError: (Object _) {});
      });
      final String script =
          'exec 3<>/dev/tcp/127.0.0.1/$kProbePort; echo PING >&3; head -c 16 <&3; exec 3<&-';
      final r = await _run('$nativeLibDir/libproot.so',
          _proot(<String>['/bin/bash', '-c', script]),
          env: _prootEnv, timeout: const Duration(seconds: 60));
      final String inbound = await got.future
          .timeout(const Duration(seconds: 5), onTimeout: () => '<none>');
      try {
        await server.close();
      } catch (_) {}
      final bool ok = inbound.contains('PING') && (r['stdout'] as String).contains('PONG');
      return <String, dynamic>{
        '_status': ok ? 'pass' : 'fail',
        'serverReceived': inbound,
        ...r,
      };
    });

    await _step('net.egress_dns', () async {
      final r1 = await _run('$nativeLibDir/libproot.so',
          _proot(<String>[
            '/bin/bash',
            '-c',
            'timeout 10 bash -c "exec 3<>/dev/tcp/1.1.1.1/443 && echo IP_TCP_OK" || echo IP_TCP_FAIL'
          ]),
          env: _prootEnv, timeout: const Duration(seconds: 60));
      final r2 = await _run('$nativeLibDir/libproot.so',
          _proot(<String>[
            '/bin/bash',
            '-c',
            'timeout 15 bash -c "exec 3<>/dev/tcp/example.com/443 && echo DNS_TCP_OK" || echo DNS_TCP_FAIL; '
                'getent hosts example.com || echo GETENT_FAIL'
          ]),
          env: _prootEnv, timeout: const Duration(seconds: 90));
      final String s1 = r1['stdout'] as String;
      final String s2 = r2['stdout'] as String;
      return <String, dynamic>{
        '_status': (s1.contains('IP_TCP_OK') && s2.contains('DNS_TCP_OK')) ? 'pass' : 'partial',
        'ipConnect': r1,
        'dnsConnect': r2,
      };
    });

    await _step('lifecycle.residual_ps', () async {
      final r = await _run('/system/bin/ps', <String>['-A', '-o', 'PID,PPID,NAME'],
          timeout: const Duration(seconds: 30));
      final String out = r['stdout'] as String;
      final List<String> hits = out
          .split('\n')
          .where((String l) =>
              l.contains('proot') ||
              l.contains('deepseek-harness') ||
              l.contains('libprootloader') ||
              l.contains('libdsh'))
          .toList();
      return <String, dynamic>{
        '_status': hits.isEmpty ? 'pass' : 'residual-found',
        'residualLines': hits,
        'psLines': out.split('\n').length,
        ...r,
      };
    });

    final counts = <String, int>{};
    for (final Map<String, dynamic> s in steps) {
      final String k = (s['status'] ?? '?').toString();
      counts[k] = (counts[k] ?? 0) + 1;
    }
    final report = <String, dynamic>{
      'probe': 'wave7-android-proot-spike',
      'runAt': DateTime.now().toUtc().toIso8601String(),
      'device': steps.isNotEmpty ? steps.first['props'] : null,
      'pkg': pkg,
      'nativeLibDir': nativeLibDir,
      'rootfs': rootfs,
      'runtimePath': runtimeInner,
      'handshakeMsToResponse': handshakeMs,
      'statusCounts': counts,
      'steps': steps,
      'buildNote':
          'targetSdk is fixed at build time (-PprobeTargetSdk); the app does not read it at runtime.',
    };
    await _writeReport(report);
    _say('report done, statuses=$counts');
    return report;
  }
}

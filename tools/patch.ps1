param(
    [ValidateSet('Install','Restore','Check')][string]$Mode = 'Install',
    [string]$GameDir = ''
)
# 한글패치 설치기 (엘 샤다이 PAWin.cpk 묶음용, 게임 데이터 미포함 차분 패치)
#   바꿀 파일마다 내 PC의 원본을 꺼내 SHA-256으로 확인하고, 차분(B4K1)으로 한글 파일을 만든 뒤 PAWin.cpk 뒤에 덧붙이고 목록만 바꾼다.
#   CPK 안의 원래 자료는 건드리지 않는다. 실행 파일 등 작은 파일 네 개는 _ko_patch_backup 에 원본을 보관하고 바꾼다.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -ReferencedAssemblies System.IO.Compression, System.Core -TypeDefinition @'
using System;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;
public class KoItem { public string name, delta, baseSha, newSha; public long off, newOff; public int size, extract, newLen; }
public static class KoCpk {
    public static int Done; public static Task Work; public static string Fail = "";
    public static string Sha(byte[] b) { using (SHA256 s = new SHA256CryptoServiceProvider()) return BitConverter.ToString(s.ComputeHash(b)).Replace("-", "").ToLowerInvariant(); }
    public static byte[] ReadAt(string path, long off, int len) { using (FileStream f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16)) return ReadAt(f, off, len); }
    static byte[] ReadAt(FileStream f, long off, int len) {
        if (off < 0 || len < 0 || off + len > f.Length) throw new InvalidDataException("파일이 예상보다 짧습니다");
        byte[] b = new byte[len]; f.Position = off; int p = 0; while (p < len) { int r = f.Read(b, p, len - p); if (r <= 0) throw new IOException("파일을 읽지 못했습니다"); p += r; } return b;
    }
    public static void WriteAt(string path, long off, byte[] b) { using (FileStream f = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read)) { if (off + b.Length > f.Length) throw new IOException("파일이 예상보다 짧습니다"); f.Position = off; f.Write(b, 0, b.Length); f.Flush(true); } }
    public static void Cut(string path, long len) { using (FileStream f = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read)) { if (f.Length < len) throw new IOException("PAWin.cpk가 원본보다 작습니다"); f.SetLength(len); f.Flush(true); } }
    // CRILAYLA 압축 풀기
    class Bits { public byte[] s; public int pos, pool, left; public int Get(int n) { int v = 0, got = 0; while (got < n) { if (left == 0) { pool = s[pos--]; left = 8; } int t = Math.Min(left, n - got); v = (v << t) | ((pool >> (left - t)) & ((1 << t) - 1)); left -= t; got += t; } return v; } }
    static byte[] Lay(byte[] s) {
        if (s.Length < 0x110 || Encoding.ASCII.GetString(s, 0, 8) != "CRILAYLA") throw new InvalidDataException("압축 형식이 다릅니다");
        int u = BitConverter.ToInt32(s, 8), h = BitConverter.ToInt32(s, 12); byte[] d = new byte[u + 0x100]; Array.Copy(s, 16 + h, d, 0, 0x100);
        Bits b = new Bits { s = s, pos = s.Length - 0x101 }; int end = d.Length - 1, c = 0; int[] lv = { 2, 3, 5, 8 };
        while (c < u) {
            if (b.Get(1) != 0) {
                int back = end - c + b.Get(13) + 3, len = 3, i; for (i = 0; i < 4; i++) { int t = b.Get(lv[i]); len += t; if (t != (1 << lv[i]) - 1) break; }
                if (i == 4) { int t; do { t = b.Get(8); len += t; } while (t == 255); }
                for (int k = 0; k < len; k++) { d[end - c] = d[back--]; c++; }
            } else { d[end - c] = (byte)b.Get(8); c++; }
        }
        return d;
    }
    static byte[] Orig(FileStream f, KoItem x) {
        try { byte[] b = ReadAt(f, x.off, x.size); if (x.size != x.extract) b = Lay(b); return Sha(b) == x.baseSha ? b : null; } catch (IndexOutOfRangeException) { return null; } catch (InvalidDataException) { return null; }
    }
    public static byte[] Delta(byte[] src, byte[] d) {
        if (d[0] != 'B' || d[1] != '4' || d[2] != 'K' || d[3] != '1') throw new InvalidDataException("차분이 손상됐습니다");
        byte[] o = new byte[BitConverter.ToUInt32(d, 4)]; int p = 8, w = 0;
        while (p < d.Length) { byte c = d[p++]; if (c == 'C') { int s = (int)BitConverter.ToUInt32(d, p), n = (int)BitConverter.ToUInt32(d, p + 4); p += 8; Buffer.BlockCopy(src, s, o, w, n); w += n; } else if (c == 'L') { int n = (int)BitConverter.ToUInt32(d, p); p += 4; Buffer.BlockCopy(d, p, o, w, n); p += n; w += n; } else throw new InvalidDataException("차분이 손상됐습니다"); }
        if (w != o.Length) throw new InvalidDataException("차분 크기가 다릅니다"); return o;
    }
    public static byte[] Entry(ZipArchive z, string n) { ZipArchiveEntry e = z.GetEntry(n); if (e == null) throw new IOException("data.zip에 " + n + " 이(가) 없습니다"); byte[] b = new byte[e.Length]; using (Stream s = e.Open()) { int p = 0; while (p < b.Length) { int r = s.Read(b, p, b.Length - p); if (r <= 0) throw new IOException("data.zip이 잘렸습니다"); p += r; } } return b; }
    // 소설 파일(japanese.dat)의 암호: 게임 런처와 같은 방식(PBKDF2-SHA1 1000회, AES-256-CBC, PKCS7)
    public static byte[] Dat(byte[] b, bool enc) {
        byte[] salt = Encoding.UTF8.GetBytes("salt\u306f\u5fc5\u305a8\u30d0\u30a4\u30c8\u4ee5\u4e0a");
        using (RijndaelManaged r = new RijndaelManaged()) using (Rfc2898DeriveBytes k = new Rfc2898DeriveBytes("HimukaizahWaTsuyoi2021", salt, 1000)) {
            r.Key = k.GetBytes(r.KeySize / 8); r.IV = k.GetBytes(r.BlockSize / 8);
            using (ICryptoTransform t = enc ? r.CreateEncryptor() : r.CreateDecryptor()) return t.TransformFinalBlock(b, 0, b.Length);
        }
    }
    static void Run(Action a) { Done = 0; Fail = ""; Work = Task.Factory.StartNew(() => { try { a(); } catch (Exception x) { Fail = x.Message; } }, TaskCreationOptions.LongRunning); }
    // 원본 확인: 하나라도 다르면 이름을 Fail에 적는다.
    public static void StartScan(string cpk, KoItem[] it) {
        Run(() => { string bad = ""; int n = 0; using (FileStream f = new FileStream(cpk, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16)) foreach (KoItem x in it) { if (Orig(f, x) == null) { n++; if (n <= 5) bad += "\n  " + x.name; } Done++; }
            if (n > 0) throw new InvalidDataException("이 패치가 만들어진 원본과 다른 파일이 " + n + "개 있습니다. 아무것도 바꾸지 않았습니다." + bad); });
    }
    public static void StartBuild(string cpk, long baseLen, long newLen, KoItem[] it, ZipArchive z) {
        Run(() => { using (FileStream f = new FileStream(cpk, FileMode.Open, FileAccess.ReadWrite, FileShare.Read, 1 << 16)) {
            if (f.Length != baseLen) throw new IOException("PAWin.cpk 크기가 바뀌었습니다"); f.SetLength(newLen);
            foreach (KoItem x in it) {
                byte[] s = Orig(f, x); if (s == null) throw new IOException("원본 파일이 다릅니다: " + x.name);
                byte[] n = Delta(s, Entry(z, x.delta)); if (n.Length != x.newLen || Sha(n) != x.newSha) throw new IOException("만든 파일이 예상과 다릅니다: " + x.name);
                f.Position = x.newOff; f.Write(n, 0, n.Length); Done++;
            }
            f.Flush(true);
        } });
    }
    public static void StartVerify(string cpk, KoItem[] it) {
        Run(() => { using (FileStream f = new FileStream(cpk, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16)) foreach (KoItem x in it) { if (Sha(ReadAt(f, x.newOff, x.newLen)) != x.newSha) throw new IOException("넣은 파일을 다시 읽어 보니 예상과 다릅니다: " + x.name); Done++; } });
    }
}
'@

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function Wait-Work([string]$label, [int]$total) {
    $last = -1
    while (-not [KoCpk]::Work.IsCompleted) {
        $q = [int][Math]::Floor(10 * [KoCpk]::Done / $total)
        if ($q -ne $last) { Write-Host "$label $($q * 10)%"; $last = $q }
        Start-Sleep -Milliseconds 200
    }
    if ([KoCpk]::Fail) { throw [KoCpk]::Fail }
}
function Save-Text([string]$p, [string]$t) { [IO.File]::WriteAllText($p, $t, (New-Object Text.UTF8Encoding $false)) }
function J([string]$a, [string]$b) { [IO.Path]::Combine($a, $b.Replace('/', '\')) }

$zip = $null
$repair = 'Steam에서 게임 우클릭 → 속성 → 설치된 파일 → "게임 파일 무결성 검사"로 원본을 되살릴 수 있습니다.'
try {
    $zipPath = J $PSScriptRoot 'data.zip'
    if (-not [IO.File]::Exists($zipPath)) { throw 'data.zip이 없습니다. ZIP 압축을 전부 푼 뒤 다시 실행하세요.' }
    $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
    $reader = New-Object IO.StreamReader($zip.GetEntry('manifest.json').Open(), [Text.Encoding]::UTF8)
    $m = $reader.ReadToEnd() | ConvertFrom-Json
    $reader.Dispose()
    Write-Host "== $($m.title) $($m.version) =="
    $root = $GameDir
    if (-not $root) { Write-Host '게임이 설치된 폴더(RunElshadai.exe가 있는 폴더)의 경로를 붙여 넣으세요.'; $root = Read-Host '게임 폴더 경로' }
    $root = $root.Trim().Trim('"'); if ($root.Length -gt 3) { $root = $root.TrimEnd('\', '/') }
    $cpk = J $root $m.cpk.file
    if (-not [IO.File]::Exists($cpk)) { throw "게임 폴더가 아닙니다. RunElshadai.exe와 Disk\data\PAWin.cpk가 있는 폴더를 지정하세요: $root" }
    Write-Host "게임 폴더: $root"
    foreach ($e in 'RunElshadai.exe', 'Win32\PAWin32Submission.exe') {
        foreach ($pr in @(Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($e)) -ErrorAction SilentlyContinue)) {
            $pp = ''; try { $pp = $pr.Path } catch {}
            if (-not $pp -or $pp -eq (J $root $e)) { throw '게임이나 런처가 실행 중입니다. 종료한 뒤 다시 실행하세요.' }
        }
    }
    $backup = J $root '_ko_patch_backup'; $btoc = J $backup 'PAWin.cpk.toc'; $sf = J $backup 'state.json'
    $olen = [long]$m.cpk.orig_len; $toff = [long]$m.cpk.toc_off; $tlen = [int]$m.cpk.toc_len
    $len = (New-Object IO.FileInfo $cpk).Length
    $curToc = ''; if ($len -ge $toff + $tlen) { $curToc = [KoCpk]::Sha([KoCpk]::ReadAt($cpk, $toff, $tlen)) }
    $st = $null; if ([IO.File]::Exists($sf)) { $st = [IO.File]::ReadAllText($sf) | ConvertFrom-Json }
    if ($st) {
        if (-not [IO.File]::Exists($btoc) -or (Get-Sha $btoc) -ne $st.orig_toc_sha256) { throw "백업한 원본 목록이 손상됐습니다. $repair" }
    }
    # none 기록 없음 / installed 이 판 설치됨 / older 다른 판 설치됨 / half 설치 도중 끊김 / changed 설치 뒤 게임 파일이 바뀜
    $state = 'none'
    if ($st) {
        if ($st.done -and $curToc -eq $st.new_toc_sha256 -and $len -eq [long]$st.new_len) { $state = $(if ($st.patch -eq $m.id) { 'installed' } else { 'older' }) }
        elseif (-not $st.done -and $len -ge [long]$st.orig_len) { $state = 'half' }
        else { $state = 'changed' }
    }
    # 작은 파일: 0 원본, 1 한글, 2 이전 판, 3 알 수 없음, 4 없음
    $rows = @(foreach ($f in $m.files) {
        $p = J $root $f.file; $h = ''; $s = 4
        if ([IO.File]::Exists($p)) { $h = Get-Sha $p; $s = 3; if ($h -eq $f.base_sha256) { $s = 0 } elseif ($h -eq $f.new_sha256) { $s = 1 } elseif ($st -and @($st.files | Where-Object { $_.file -eq $f.file -and $_.new_sha256 -eq $h }).Count) { $s = 2 } }
        New-Object PSObject -Property @{ f = $f; path = $p; bak = (J $backup $f.file); s = $s }
    })
    $changed = "설치한 뒤 게임 파일이 바뀌었습니다(게임 업데이트나 파일 복구). 아무것도 바꾸지 않았습니다. $repair 그런 다음 게임 폴더의 _ko_patch_backup 폴더를 지우고 다시 설치하세요."

    # 원본으로 되돌리기(설치 실패와 이전 판 갱신에도 쓴다)
    function Undo {
        foreach ($r in $rows) {
            if ([IO.File]::Exists($r.path + '.kotmp')) { [IO.File]::Delete($r.path + '.kotmp') }
            if ([IO.File]::Exists($r.bak)) {
                $h = ''; if ([IO.File]::Exists($r.path)) { $h = Get-Sha $r.path }
                $b = Get-Sha $r.bak
                if ($h -ne $b) { [IO.File]::Copy($r.bak, $r.path + '.kotmp', $true); if ((Get-Sha ($r.path + '.kotmp')) -ne $b) { throw "되돌리지 못했습니다: $($r.f.file)" }; [IO.File]::Copy($r.path + '.kotmp', $r.path, $true); [IO.File]::Delete($r.path + '.kotmp') }
            }
        }
        if ([IO.File]::Exists($btoc)) {
            $o = [IO.File]::ReadAllBytes($btoc)
            [KoCpk]::WriteAt($cpk, $toff, $o)
            [KoCpk]::Cut($cpk, $olen)
            if ([KoCpk]::Sha([KoCpk]::ReadAt($cpk, $toff, $tlen)) -ne [KoCpk]::Sha($o)) { throw '원본 목록을 되돌리지 못했습니다. 다시 실행하세요.' }
        }
    }
    function Clear-Backup {
        foreach ($t in @($rows | ForEach-Object { $_.bak }) + @($btoc, $sf)) { if ([IO.File]::Exists($t)) { [IO.File]::Delete($t) } }
        if ([IO.Directory]::Exists($backup)) {
            foreach ($d in @([IO.Directory]::GetDirectories($backup))) { if (-not [IO.Directory]::GetFileSystemEntries($d).Length) { [IO.Directory]::Delete($d) } }
            if (-not [IO.Directory]::GetFileSystemEntries($backup).Length) { [IO.Directory]::Delete($backup) }
        }
    }

    if ($Mode -eq 'Restore') {
        if ($state -eq 'none') {
            if ([IO.Directory]::Exists($backup)) { throw "원본 기록이 없어 되돌릴 수 없습니다. $repair" }
            Write-Host '이 설치기로 설치한 한글패치가 없습니다. 바꾼 것이 없습니다.'; return
        }
        if ($state -eq 'changed' -or @($rows | Where-Object { $_.s -eq 3 }).Count) { throw $changed }
        Undo; Clear-Backup
        Write-Host '원상복구 완료. 게임 파일이 설치 전과 같은 상태가 됐습니다.'; return
    }

    $items = [KoItem[]]@(foreach ($f in $m.cpk.items) { $x = New-Object KoItem; $x.name = $f.name; $x.delta = $f.delta; $x.baseSha = $f.base_sha256; $x.newSha = $f.new_sha256; $x.off = $f.off; $x.size = $f.size; $x.extract = $f.extract; $x.newOff = $f.new_off; $x.newLen = $f.new_len; $x })
    $n = $items.Count
    if ($Mode -eq 'Check') {
        $names = @('원본', '한글', '이전 판 한글', '알 수 없음', '없음')
        foreach ($r in $rows) { Write-Host "  $($r.f.file): $($names[$r.s])" }
        Write-Host "  $($m.cpk.file): $(if ($curToc -eq $m.cpk.orig_toc_sha256 -and $len -eq $olen) { '원본' } elseif ($curToc -eq $m.cpk.new_toc_sha256) { '한글' } elseif ($state -eq 'older') { '이전 판 한글' } else { '알 수 없음' })"
        switch ($state) {
            'installed' { [KoCpk]::StartVerify($cpk, $items); Wait-Work '검사' $n; if (@($rows | Where-Object { $_.s -ne 1 }).Count) { Write-Host '상태: 설치된 파일 일부가 바뀌었습니다. [원상복구]한 뒤 다시 설치하세요.' } else { Write-Host '상태: 한글패치가 설치되어 있습니다.' } }
            'older' { Write-Host '상태: 다른 판의 한글패치가 설치되어 있습니다. [설치]를 누르면 이 판으로 바꿉니다.' }
            'half' { Write-Host '상태: 설치가 중간에 끊겼습니다. [설치]를 다시 누르거나 [원상복구]를 누르세요.' }
            'changed' { Write-Host "상태: $changed" }
            default { if ($curToc -eq $m.cpk.orig_toc_sha256 -and $len -eq $olen -and -not @($rows | Where-Object { $_.s -ne 0 }).Count) { Write-Host '상태: 원본입니다. 설치할 수 있습니다.' } else { Write-Host '상태: 이 패치가 모르는 버전입니다. 설치할 수 없습니다.' } }
        }
        return
    }

    # 설치
    if ($state -eq 'changed') { throw $changed }
    if ($state -eq 'installed' -and -not @($rows | Where-Object { $_.s -ne 1 }).Count) { Write-Host '이미 설치되어 있습니다.'; return }
    if (@($rows | Where-Object { $_.s -ge 3 }).Count) { foreach ($r in ($rows | Where-Object { $_.s -ge 3 })) { Write-Host "  이 패치가 모르는 파일: $($r.f.file)" }; throw "게임 버전이 다르거나 다른 모드가 적용되어 있습니다. 아무것도 바꾸지 않았습니다. $repair" }
    $free = -1; try { $free = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($root))).AvailableFreeSpace } catch {}
    if ($free -ge 0 -and $free -lt [long]$m.need_bytes) { throw "게임이 있는 드라이브의 여유 공간이 모자랍니다. $([Math]::Ceiling($m.need_bytes / 1GB))GB 이상 비운 뒤 다시 실행하세요. 아무것도 바꾸지 않았습니다." }
    if ($st) { Write-Host '먼저 원본으로 되돌립니다.'; Undo; Clear-Backup; $len = (New-Object IO.FileInfo $cpk).Length; $curToc = [KoCpk]::Sha([KoCpk]::ReadAt($cpk, $toff, $tlen)); foreach ($r in $rows) { if ((Get-Sha $r.path) -ne $r.f.base_sha256) { throw "원본과 다른 파일입니다: $($r.f.file)" } } }
    elseif (@($rows | Where-Object { $_.s -ne 0 }).Count) { throw "한글 파일 일부가 이미 들어 있지만 원본 기록이 없습니다. $repair" }
    if ($len -ne $olen -or $curToc -ne $m.cpk.orig_toc_sha256) { throw "PAWin.cpk가 이 패치가 만들어진 버전과 다릅니다. 아무것도 바꾸지 않았습니다. $repair" }
    Write-Host "바꿀 파일 $($n)개의 원본을 확인합니다."
    [KoCpk]::StartScan($cpk, $items); Wait-Work '확인' $n
    try {
        foreach ($r in $rows) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($r.bak)); [IO.File]::Copy($r.path, $r.bak, $true); if ((Get-Sha $r.bak) -ne $r.f.base_sha256) { throw "백업을 만들지 못했습니다: $($r.f.file)" } }
        $toc = [KoCpk]::ReadAt($cpk, $toff, $tlen); [IO.File]::WriteAllBytes($btoc, $toc)
        $rec = @{ patch = $m.id; done = $false; orig_len = $olen; new_len = [long]$m.cpk.new_len; orig_toc_sha256 = $m.cpk.orig_toc_sha256; new_toc_sha256 = $m.cpk.new_toc_sha256; files = @($m.files | ForEach-Object { @{ file = $_.file; new_sha256 = $_.new_sha256 } }) }
        Save-Text $sf ($rec | ConvertTo-Json -Depth 4)
        Write-Host '한글 파일을 만들어 넣습니다.'
        [KoCpk]::StartBuild($cpk, $olen, [long]$m.cpk.new_len, $items, $zip); Wait-Work '설치' $n
        [KoCpk]::StartVerify($cpk, $items); Wait-Work '검사' $n
        foreach ($r in $rows) {
            $b = [IO.File]::ReadAllBytes($r.path); $pdf = $r.f.PSObject.Properties['transform']
            if ($pdf) { $b = [KoCpk]::Dat($b, $false); if ([KoCpk]::Sha($b) -ne $r.f.plain_base_sha256) { throw "원본과 다른 파일입니다: $($r.f.file)" } }
            $b = [KoCpk]::Delta($b, [KoCpk]::Entry($zip, $r.f.delta))
            if ($pdf) { $b = [KoCpk]::Dat($b, $true) }
            if ([KoCpk]::Sha($b) -ne $r.f.new_sha256) { throw "만든 파일이 예상과 다릅니다: $($r.f.file)" }
            [IO.File]::WriteAllBytes($r.path + '.kotmp', $b)
        }
        foreach ($r in $rows) { [IO.File]::Copy($r.path + '.kotmp', $r.path, $true); [IO.File]::Delete($r.path + '.kotmp') }
        $nt = [KoCpk]::Delta($toc, [KoCpk]::Entry($zip, $m.cpk.toc_delta)); if ([KoCpk]::Sha($nt) -ne $m.cpk.new_toc_sha256) { throw '목록을 만들지 못했습니다' }
        [KoCpk]::WriteAt($cpk, $toff, $nt)
        $rec.done = $true; Save-Text $sf ($rec | ConvertTo-Json -Depth 4)
    } catch {
        $err = $_.Exception; while ($err.InnerException) { $err = $err.InnerException }
        Write-Host '설치 중 오류가 나서 되돌립니다.'
        try { Undo; Clear-Backup; Write-Host '원래 상태로 되돌렸습니다.' } catch { Write-Host '되돌리는 중에도 오류가 났습니다. 게임과 설치 창을 닫고 [원상복구]를 누르세요.' }
        if ($err -is [UnauthorizedAccessException]) { throw "게임 폴더에 쓸 권한이 없습니다. 설치.cmd를 마우스 오른쪽 버튼으로 눌러 '관리자 권한으로 실행'하세요." }
        throw $err.Message
    }
    Write-Host "설치 완료 (묶음 안 파일 $($n)개, 바깥 파일 $($rows.Count)개). 되돌릴 때 쓸 원본은 $backup 에 보관했습니다."
} catch {
    Write-Host ''
    $err = $_.Exception; while ($err.InnerException) { $err = $err.InnerException }
    Write-Host "오류: $($err.Message)" -ForegroundColor Red
    exit 1
} finally {
    if ($zip) { $zip.Dispose() }
}

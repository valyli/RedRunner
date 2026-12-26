"""EXP-0078：给 RedRunner 的 34 个音效换成程序合成的替身（原音效来源没写明许可）。
文件名、格式、时长和原版一一对应（两边引擎导入同一批文件），输出 audio-synth/Sounds/...，Unity 版覆盖进 Assets/Sounds，Godot 版拷进 res://Sounds。
运行：python3 tools/synth_audio.py（只要 numpy + ffmpeg；固定种子，重跑结果一样）"""
import subprocess, wave
from pathlib import Path
import numpy as np

SR = 44100
H = Path(__file__).resolve().parent.parent
SRC = H / 'redrunner-unity/Assets/Sounds'
OUT = H / 'audio-synth/Sounds'
rng = np.random.default_rng(78)

def t(d): return np.arange(int(SR * d)) / SR
def env(n, a=0.005, r=None):
    x = np.ones(n); na = max(1, int(a * SR)); x[:na] = np.linspace(0, 1, na)
    if r is None: x *= np.exp(-np.linspace(0, 6, n))
    return x
def lp(x, k):  # 简单滑动平均低通
    return np.convolve(x, np.ones(k) / k, mode='same')
def noise(n): return rng.standard_normal(n)
def tone(f0, f1, d):
    tt = t(d); f = np.linspace(f0, f1, len(tt)); return np.sin(2 * np.pi * np.cumsum(f) / SR)

def make(rel, d):
    n = int(SR * d); name = Path(rel).stem.lower()
    if 'footstep' in name:
        k = int(rel.split('_')[-1].split('.')[0]); x = lp(noise(n), 6 + k % 5) * env(n) * 0.5
    elif 'grounded' in name: x = (lp(noise(n), 20) + 0.6 * tone(120, 60, d)) * env(n) * 0.6
    elif name == 'jump': x = tone(300, 700, d) * env(n) * 0.4
    elif name == 'coin': x = (tone(988, 988, d) * (t(d) < 0.08) + tone(1319, 1319, d) * (t(d) >= 0.08)) * env(n) * 0.4
    elif name == 'chest': x = (lp(noise(n), 40) * 0.4 + tone(220, 180, d) * 0.3) * env(n, r=1) * np.exp(-t(d))
    elif name == 'click': x = tone(1800, 1200, d) * env(n) * 0.4
    elif name == 'saw sawing' or name == 'saw': x = (np.sign(np.sin(2 * np.pi * 180 * t(d))) * 0.2 + lp(noise(n), 3) * 0.2) * (0.6 + 0.4 * np.sin(2 * np.pi * 6 * t(d)))
    elif name == 'spike': x = lp(noise(n), 2) * env(n) * 0.6
    elif 'mace' in name: x = (lp(noise(n), 60) + tone(80, 40, d)) * env(n) * 0.7
    elif 'splash' in name: x = lp(noise(n), 8) * env(n) * 0.6
    elif name == 'water': x = lp(noise(n), 30) * 0.3 * (0.7 + 0.3 * np.sin(2 * np.pi * 0.2 * t(d)))
    elif name == 'wind': x = lp(noise(n), 200) * 2.0 * (0.6 + 0.4 * np.sin(2 * np.pi * 0.05 * t(d)))
    elif name == 'birds':
        x = np.zeros(n)
        for s in rng.uniform(0, d - 0.3, int(d * 1.5)):
            i = int(s * SR); c = tone(rng.uniform(2500, 4000), rng.uniform(3000, 5000), 0.12) * env(int(0.12 * SR)) * 0.15
            x[i:i + len(c)] += c[:n - i]
    else: raise SystemExit(f'没对上：{rel}')
    return np.clip(x, -1, 1)

def main():
    files = sorted(p for p in SRC.rglob('*') if p.is_file() and p.suffix != '.meta')
    assert len(files) == 34, len(files)
    for p in files:
        rel = str(p.relative_to(SRC))
        d = float(subprocess.check_output(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', str(p)]))
        x = (make(rel, d) * 32767).astype('<i2')
        o = OUT / rel; o.parent.mkdir(parents=True, exist_ok=True)
        w = o.with_suffix('.wav') if p.suffix != '.wav' else o
        with wave.open(str(w), 'wb') as f:
            f.setnchannels(1); f.setsampwidth(2); f.setframerate(SR); f.writeframes(x.tobytes())
        if p.suffix != '.wav':
            subprocess.run(['ffmpeg', '-y', '-v', 'error', '-i', str(w), '-q:a', '4', str(o)], check=True); w.unlink()
    print('ok', len(files), OUT)

main()

// 无界面打包（EXP-0078 RedRunner 移植对比）：
//   unity-editor -batchmode -quit -projectPath <工程> -executeMethod BuildRedRunner.Build -benchTarget linux|android -benchOut <路径> [-benchPkg <包名>]
// 照 exp/realistic-scene/unity/Assets/Editor/BuildBench.cs 的做法（复制改写，不引用原文件），但只动出包必须的设置：
//   原工程的渲染管线（内置管线 + PostProcessing v2）、图形 API（Android 只有 GLES3；Linux 自动）、画质档、贴图压缩、屏幕方向全部不改。
//   只打 Assets/Scenes/Play.unity（EditorBuildSettings 里登记的是一个不存在的 Gooose.unity）。
// 每一步写进工程目录下的 build_report.txt。
using System;
using System.IO;
using System.Text;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;
using UnityEngine;
using UnityEngine.Rendering;

public static class BuildRedRunner
{
    const string Scene = "Assets/Scenes/Play.unity";
    static readonly StringBuilder rep = new StringBuilder();
    static void R(string s) { rep.AppendLine(s); Debug.Log("[BuildRedRunner] " + s); }

    static string Arg(string name, string def)
    {
        var a = Environment.GetCommandLineArgs();
        int i = Array.IndexOf(a, name);
        return i >= 0 && i + 1 < a.Length ? a[i + 1] : def;
    }

    public static void Build()
    {
        try { DoBuild(); }
        catch (Exception e) { R("!! 异常 " + e); File.WriteAllText("build_report.txt", rep.ToString()); EditorApplication.Exit(1); }
    }

    static void DoBuild()
    {
        string target = Arg("-benchTarget", "android");
        string outPath = Arg("-benchOut", target == "linux" ? "Build/linux/redrunner.x86_64" : "Build/redrunner-unity.apk");
        string pkg = Arg("-benchPkg", "com.aiqa.enginecmp.redrunner.unity");
        R($"Unity {Application.unityVersion}  target={target}  out={outPath}  pkg={pkg}");
        // EXP-0078 检查点后：-benchNoSplash 关掉 Personal 启动画面（原包开着，G7 冷启动对 Unity 不公平）
        //   每次都显式设（原工程是开着的），不然改过的设置会留在打包机工程里，下次不带参数也是关的
        PlayerSettings.SplashScreen.show = Array.IndexOf(Environment.GetCommandLineArgs(), "-benchNoSplash") < 0;
        R($"启动画面 show={PlayerSettings.SplashScreen.show}");
        if (AssetDatabase.LoadAssetAtPath<SceneAsset>(Scene) == null) throw new Exception("没有场景 " + Scene);

        // 原工程状态（只记录，不改）
        var srp = GraphicsSettings.defaultRenderPipeline;
        R($"渲染管线 = {(srp ? srp.name : "内置管线（Built-in）")}；画质档 {string.Join(",", QualitySettings.names)}，当前 {QualitySettings.names[QualitySettings.GetQualityLevel()]}");
        R($"Android 图形 API：自动={PlayerSettings.GetUseDefaultGraphicsAPIs(BuildTarget.Android)} 列表={string.Join(",", PlayerSettings.GetGraphicsAPIs(BuildTarget.Android))}");
        R($"Linux 图形 API：自动={PlayerSettings.GetUseDefaultGraphicsAPIs(BuildTarget.StandaloneLinux64)} 列表={string.Join(",", PlayerSettings.GetGraphicsAPIs(BuildTarget.StandaloneLinux64))}");
        R($"颜色空间 {PlayerSettings.colorSpace}；屏幕方向 {PlayerSettings.defaultInterfaceOrientation}；版本 {PlayerSettings.bundleVersion} / versionCode {PlayerSettings.Android.bundleVersionCode}");

        PlayerSettings.enableFrameTimingStats = true;  // 规格第 5 节：主线程 / GPU 帧时间
        R("Frame Timing Stats = " + PlayerSettings.enableFrameTimingStats);

        BuildTarget bt;
        if (target == "linux")
        {
            var nbt = NamedBuildTarget.Standalone;
            PlayerSettings.SetScriptingBackend(nbt, ScriptingImplementation.Mono2x);
            PlayerSettings.fullScreenMode = FullScreenMode.Windowed;
            PlayerSettings.defaultScreenWidth = 2340;
            PlayerSettings.defaultScreenHeight = 1080;
            PlayerSettings.resizableWindow = false;
            PlayerSettings.usePlayerLog = true;
            bt = BuildTarget.StandaloneLinux64;
            R("Linux64: Mono 窗口 2340x1080（只给打包机无界面核对跑测流程和截图用）");
        }
        else
        {
            var nbt = NamedBuildTarget.Android;
            PlayerSettings.SetApplicationIdentifier(nbt, pkg);
            PlayerSettings.SetScriptingBackend(nbt, ScriptingImplementation.IL2CPP);
            PlayerSettings.Android.targetArchitectures = AndroidArchitecture.ARM64;
            // 最低 API：用 6000.7 的默认值。6000.7 支持的最低档是 26（设成更低会报 "Minimum supported Android API level is 26" 并拒绝），
            // 升级时编辑器已经把工程里的值抬到这一档，这里不改，只记录
            R($"最低 API：{PlayerSettings.Android.minSdkVersion}({(int)PlayerSettings.Android.minSdkVersion})（沿用升级后的值 = 6000.7 支持的最低档）；目标 API {PlayerSettings.Android.targetSdkVersion}");
            EditorUserBuildSettings.buildAppBundle = false;
            bt = BuildTarget.Android;
            R($"Android: IL2CPP ARM64 release，包名 {pkg}，贴图压缩 {EditorUserBuildSettings.androidBuildSubtarget}，裁剪 {PlayerSettings.GetManagedStrippingLevel(nbt)}");
        }
        EditorUserBuildSettings.development = false;
        AssetDatabase.SaveAssets();

        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outPath)));
        var res = BuildPipeline.BuildPlayer(new BuildPlayerOptions
        {
            scenes = new[] { Scene },
            locationPathName = outPath,
            target = bt,
            options = BuildOptions.None,
        });
        R($"打包结果 {res.summary.result} 大小 {res.summary.totalSize} 用时 {res.summary.totalTime}");
        foreach (var st in res.steps) foreach (var m in st.messages) if (m.type == LogType.Error || m.type == LogType.Exception) R("  错误 " + m.content);
        File.WriteAllText("build_report.txt", rep.ToString());
        EditorApplication.Exit(res.summary.result == BuildResult.Succeeded ? 0 : 1);
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// 兼容未声明 namespace 的旧版 Flutter 插件
//
// AGP 8 要求每个 Android 模块在构建脚本中显式声明 namespace，而部分老插件
// 只在 AndroidManifest 里写了 package，导致构建报“Namespace not specified”。
// 这里在 Android 插件被应用时，为缺少 namespace 的模块补上，取值使用模块自身的 group
// （插件在应用 Android 插件前已设置好 group）。
subprojects {
    val subproject = this
    plugins.withId("com.android.library") {
        runCatching {
            subproject.extensions.findByName("android")?.withGroovyBuilder {
                if (getProperty("namespace") == null) {
                    setProperty("namespace", subproject.group.toString())
                }
            }
        }
    }
}


tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

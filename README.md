# ffmpeg-build

为 [Bili23 Downloader](https://github.com/ScottSloan/Bili23-Downloader) 定制的精简版 FFmpeg，同时提供 `ffmpeg` 和 `ffprobe`。

全部产物都由 GitHub Actions 公开构建，并发布到本仓库的 [Releases](https://github.com/ScottSloan/ffmpeg-build/releases)。Bili23 3.x 打包时直接使用 Release 中的产物，下载后先校验 SHA-256。2.x 的 FFmpeg 随 [Python-Static](https://github.com/ScottSloan/Python-Static) 的运行时发布，位于运行时的 `bundle/` 目录。

## 概览

| 项目 | 说明 |
| --- | --- |
| FFmpeg | 9.0.1 |
| libmp3lame | 3.100（源码包 `lame-3.100.tar.gz` 放在仓库中） |
| zlib | 1.4（Windows、Linux 从源码编译后静态链接；macOS 使用系统自带的 libz） |
| 程序 | `ffmpeg`、`ffprobe`（不生成 ffplay） |
| 链接方式 | 静态链接，除系统库外没有其他依赖 |
| 许可证 | 产物按 GPL-2.0-or-later 分发，见[许可证](#许可证) |

版本号和源码校验值记录在 [`config/versions.env`](config/versions.env) 中，configure 参数记录在 [`config/configure.args`](config/configure.args) 中。这两个文件是唯一的来源，本地编译和 CI 都读取它们。

构建时只保留程序用到的组件：先用 `--disable-everything` 关闭全部组件，再逐项开启。网络、设备、外部库的自动检测（`--disable-autodetect`）和 AVX-512 也都关闭。

| 组件 | 启用项 |
| --- | --- |
| 解复用器 | concat、ffmetadata、mov（含 mp4 / m4a）、flv、mp3、flac、eac3、matroska、image2、ass |
| 复用器 | mp4、ipod、flv、mp3、flac、eac3、matroska |
| 解码器 | h264、hevc、av1、aac、flac、eac3、ac3、mjpeg、png、webp、ass |
| 编码器 | libmp3lame、flac、mjpeg、png、ass、mov_text（configure 名为 `movtext`） |
| 解析器 | mjpeg、h264、hevc、av1、aac、flac、ac3（含 E-AC-3） |
| 比特流过滤器 | h264_mp4toannexb |
| 滤镜 | scale、format、null、copy、aresample、aformat、anull |
| 协议 | file、concat、pipe |
| 外部库 | zlib、libmp3lame |

Bili23 必须用到的组件列在 [`components.txt`](components.txt) 中，构建过程会逐项检查，见[检查](#检查)。

## 支持平台

| 产物 | 平台 | 构建方式 | 最低系统要求 |
| --- | --- | --- | --- |
| `ffmpeg-x86_64-pc-windows-msvc.zip` | Windows x64 | 在 `ubuntu-24.04` 上用 mingw-w64（GCC）交叉编译 | Windows 10 1809 |
| `ffmpeg-x86_64-apple-darwin.tar.xz` | macOS Intel | 在 `macos-15-intel` 上原生编译 | macOS 12 Monterey |
| `ffmpeg-aarch64-apple-darwin.tar.xz` | macOS Apple Silicon | 在 `macos-15` 上原生编译 | macOS 12 Monterey |
| `ffmpeg-x86_64-unknown-linux-musl.tar.xz` | Linux x64 | 在 `ubuntu-24.04` 上的 Alpine 容器中编译，musl 全静态 | 不依赖 glibc，任意发行版均可运行 |
| `ffmpeg-aarch64-unknown-linux-musl.tar.xz` | Linux arm64 | 在 `ubuntu-24.04-arm` 上的 Alpine 容器中编译，musl 全静态 | 同上 |

产物名中的 target triple 表示这个产物可以直接给哪个 Rust target 使用，方便 3.x 按 Tauri sidecar 的规则命名。它不一定等于实际使用的工具链：

- Windows 版其实是用 mingw-w64 编译的，但 exe 与 Rust 的 ABI 无关，可以直接用于 `x86_64-pc-windows-msvc`。
- Linux 版是全静态的，可以同时用于 `*-unknown-linux-gnu` 和 `*-unknown-linux-musl`。

实际使用的工具链记录在每个产物的 `BUILDINFO.json` 中。

Windows 版只依赖系统自带的 DLL（包括 `msvcrt.dll`），不需要 UCRT。产物没有用到 Windows 10 才有的 API，2.x 也曾在 Windows 7 上使用这个版本，但没有在 Windows 7 实机上验证过。

## Release

推送形如 `v<FFmpeg 版本>-<构建序号>` 的 tag（例如 `v9.0.1-1`）时，工作流会构建全部平台，全部检查通过后创建**草稿** Release，由维护者确认后手动发布。只改了组件或构建方式、FFmpeg 版本不变时，递增构建序号即可。tag 中的版本号必须与 `config/versions.env` 一致，否则 release job 会失败。

Release 附件：

| 文件 | 内容 |
| --- | --- |
| `ffmpeg-<target>.zip` / `.tar.xz` | 5 个平台的产物。解压后是同名目录，内含 `ffmpeg`、`ffprobe`、`LICENSE.md`、`COPYING.GPLv2`、`COPYING.LAME`、`LICENSE.zlib`（macOS 没有这一项）和 `BUILDINFO.json` |
| `configure-<target>.txt` | 各平台完整的 configure 参数 |
| `buildinfo.json` | 汇总信息：FFmpeg / LAME / zlib 的版本与源码 SHA-256、各平台的 runner 镜像、容器镜像 digest、编译器、configure 参数、二进制的 SHA-256、git commit、构建记录链接 |
| `SHA256SUMS` | 以上全部附件及源码包的 SHA-256 |
| `COPYING.GPLv2` | GPL 第 2 版全文 |
| `ffmpeg-9.0.1.tar.xz`、`.asc`、`lame-3.100.tar.gz`、`zlib-1.4.tar.gz` | 完整的对应源码 |

校验下载的文件：

```bash
sha256sum -c SHA256SUMS --ignore-missing
```

手动触发（`workflow_dispatch`）时执行同样的构建和检查，但不发布 Release。全部附件会打包成 `release-preview` artifact，可以下载下来预览。

## 检查

只要有一项检查不通过，构建就会失败：

1. **源码**（[`scripts/fetch-sources.sh`](scripts/fetch-sources.sh)）
   - FFmpeg 源码包：用入库的官方公钥（[`config/ffmpeg-devel.asc`](config/ffmpeg-devel.asc)）验证 GPG 签名，并要求签名者的指纹与 `versions.env` 中固定的值一致。验签通过后，再比对固定的 SHA-256。
   - LAME 和 zlib：比对固定的 SHA-256。
2. **编译期**（[`scripts/check-config.sh`](scripts/check-config.sh)）
   - `configure.args` 中 `--enable-<类别>=…` 列出的每个名字，以及 `components.txt` 中的每一项，都必须出现在 `config_components.h` 中。configure 遇到不存在的组件名只会悄悄忽略，曾因此漏掉 `.m4a` 用的 `ipod` 复用器，所以要逐个检查。
   - GPL 开启，version3、nonfree 关闭。
3. **静态检查**（[`scripts/verify.sh`](scripts/verify.sh)），各平台检查的内容如下：
   - Windows：只依赖系统 DLL。
   - Linux：ELF 中没有 `INTERP` 和 `NEEDED`，即全静态。
   - macOS：`otool -L` 只列出 `/usr/lib` 和 `/System` 下的库，架构单一且正确，`minos` 为 12.0。
4. **运行期与功能冒烟**（[`scripts/smoke.sh`](scripts/smoke.sh)）：在能运行产物的 runner 上执行，Windows 产物在 `windows-2025` 上运行。
   - 版本号、configure 参数、二进制的 SHA-256 与 `BUILDINFO.json` 一致。
   - `ffmpeg -L` 显示 GPL 第 2 版或更新版本。
   - 运行期的组件列表包含 `components.txt` 中的全部组件。
   - 照搬 Bili23 3.x 构造的命令执行一遍，覆盖合并音视频（AVC / HEVC，AAC / FLAC / E-AC-3）、MP4 与 MKV 的封面、MP4 的 mov_text 字幕轨、MKV 的 ASS 字幕轨、章节、FLV 分段拼接、m4a 转 mp3、音频重封装。产物用本次构建的 `ffprobe -print_format json` 读取并检查。其中一个用例的文件名是中文。
   - 测试输入由 [`scripts/make-fixtures.sh`](scripts/make-fixtures.sh) 用 Ubuntu 自带的完整版 ffmpeg 生成，与被测产物无关。

## 本地编译

```bash
./build.sh <target>
```

`<target>` 取上表中的一个。产物输出到 `dist/`，中间文件放在 `work/<target>/`。源码包会自动下载到 `sources/` 并校验，这一步需要 `curl` 和 `gpg`。

| target | 环境与依赖 |
| --- | --- |
| `x86_64-pc-windows-msvc` | Linux：`sudo apt install mingw-w64 nasm make zip` |
| `*-apple-darwin` | 对应架构的 Mac：Xcode 命令行工具，Intel 还需要 `brew install nasm` |
| `*-unknown-linux-musl` | 对应架构的 Linux，需要 Docker；脚本自动在 `alpine:3.24` 容器中编译 |

编译完成后可以运行检查：

```bash
./scripts/verify.sh <target>
./scripts/make-fixtures.sh fixtures      # 需要完整版 ffmpeg
./scripts/smoke.sh work/<target>/pkg/ffmpeg-<target> fixtures   # 需要 jq
```

在 Windows 上本地编译，可以在 WSL 中运行 `./build.sh x86_64-pc-windows-msvc`。

## 修改组件与升级

- **增删组件**：修改 `config/configure.args`。如果这是 Bili23 必须用到的组件，同时加入 `components.txt`。组件名不一定等于文件扩展名：例如 `.m4a` 对应的复用器是 `ipod`，`.ec3` 对应的是 `eac3`，MP4 的解复用器叫 `mov`，E-AC-3 由 `ac3` 解析器处理。可以在 FFmpeg 源码目录中用 `./configure --list-demuxers` 查询，muxers、decoders、encoders、filters、protocols 同理。
- **升级 FFmpeg、LAME 或 zlib**：修改 `config/versions.env` 中的版本号和 SHA-256。FFmpeg 的 SHA-256 要在验签通过之后再填写：先把 `FFMPEG_SHA256` 改成新包的值，运行 `./scripts/fetch-sources.sh`，GPG 验签和 SHA-256 比对都通过才算完成。
- **发布**：合并到 `main` 后推送新 tag，检查草稿 Release 无误后手动发布。

## 许可证

- **产物**：构建时启用了 `--enable-gpl`，没有启用 `--enable-version3` 和 `--enable-nonfree`，因此 `ffmpeg` 和 `ffprobe` 整体按 **GPL-2.0-or-later** 分发。
  - 静态链接的 libmp3lame 采用 LGPL-2.0-or-later；zlib 采用 Zlib 许可。
  - 每个 Release 都附带完整的对应源码，以及构建脚本对应的 tag。
- **本仓库**：构建脚本和配置文件按 GPL-2.0-or-later 授权，全文见 [`LICENSE`](LICENSE)。`lame-3.100.tar.gz` 适用它自己的 LGPL。

# 构建与打包命令

发布包已经包含固定的 ARM64 核心和离线 vendored 依赖。普通重建需要 Python 3 和 Go 1.24 或更高版本；本次发布实际使用 Go 1.26.5。

## Windows PowerShell

在完整项目源码目录执行：

```powershell
.\build.ps1 -Go "C:\path\to\go.exe" -Python "python" -Output "dist/singbox.tar.gz"
```

它会依次运行辅助程序的 Go 测试和 `go vet`、以 `CGO_ENABLED=0 GOOS=linux GOARCH=arm64` 重建 `singbox-sub`、生成离线包并验证包结构和二进制架构。

只重新打包已经就绪的文件：

```powershell
python tools/package.py --output dist/singbox.tar.gz
python tools/verify_package.py dist/singbox.tar.gz
Get-FileHash dist/singbox.tar.gz -Algorithm SHA256
```

## Linux

```sh
./build.sh dist/singbox.tar.gz
```

若两份 ARM64 二进制已经就绪，也可使用 Koolshare 传统格式命令：

```sh
cd plugin
tar -czf ../singbox.tar.gz singbox
```

传统 `tar` 命令依赖当前文件系统已经正确保存 LF 换行和 POSIX 权限。发布时优先使用 `tools/package.py`，因为它会确定性写入目录、权限、所有者和时间戳。

## 项目源码归档

```powershell
python tools/package_source.py --output dist/singbox-koolshare-0.1.0-source.tar.gz
```

该归档包含插件的全部 Shell、ASP/JavaScript、Go、Python、测试、可编辑规则来源、vendor、许可和构建工具；不包含可重新生成的 `dist` 与缓存目录。sing-box 核心的所有链接依赖源码另见对应源码归档。

## 完全离线重建 sing-box 核心

解压交付的 `sing-box-1.13.14-corresponding-source.tar.gz`，安装官方 Go 1.26.5。无需 C 编译器，也不会访问网络。

Windows：

```powershell
powershell -ExecutionPolicy Bypass -File build\build-linux-arm64.ps1 -Go "C:\path\to\go.exe"
```

Linux：

```sh
GO=/path/to/go ./build/build-linux-arm64.sh
```

脚本强制使用归档内的文件型 `GOPROXY`、新的独立缓存和 `GOSUMDB=off`，并要求结果 SHA-256 为：

```text
1db8e8e8815ae97a1a67bf284d223466c72fe73315f238ef211bb6d87781c3b8
```

## 规则重建

在可执行 sing-box 1.13.14 的构建主机上运行：

```sh
python3 rules-source/build_rules.py \
  --sing-box /path/to/sing-box \
  --output plugin/singbox/rules
```

发布验证会把重建结果与包内两份 SRS 和 IPv4 CIDR 文本逐字节比较。

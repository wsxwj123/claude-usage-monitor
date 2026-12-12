# CZstd

内嵌的 zstd 解码器，只供 `UsageCore` 解压 Claude Desktop 缓存中的 zstd 响应体。macOS 没有系统自带的 zstd 解码器。

## 内容

| 文件 | 说明 |
|---|---|
| `zstddeclib.c` | 官方单文件解码器，由上游合并脚本生成，原样未改 |
| `include/CZstd.h` | 本项目自写，只声明 4 个解码函数与 2 个常量 |
| `LICENSE` | 上游 BSD 许可原文 |

## 来源与校验

- 版本：zstd v1.5.7。
- 来源：GitHub facebook/zstd release v1.5.7 的资产 `zstd-1.5.7.tar.gz`（2,434,947 字节）。
- 压缩包 sha256：`eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3`，与 release 附带的 `.sha256` 一致。
- `zstddeclib.c` sha256：`5eb38abe0a7eea13674b312a006df72002d4192f0f0b4d09e6f03fb927a1f3d0`（927,181 字节）。
- GPG：`.sig` 的签发者为 signing@zstd.net（指纹 `4EF4AC63455FC9F4545D9B7DEF8FE99528B52FFD`）。生成时本机没有该公钥，签名未校验。
- 第二来源：与 Codenotch 仓库 `Sources/Vendor/zstd/zstddeclib.c` 逐字节一致。release 附带的 sha256 与压缩包同源，只能发现传输损坏；这项比对提供了独立于下载渠道的印证。
- 生成日期：2026-12-12。

## 再生成步骤

1. 把 `zstd-1.5.7.tar.gz` 与同页的 `zstd-1.5.7.tar.gz.sha256` 放入一个新建的空目录。
2. 运行 `shasum -a 256 -c zstd-1.5.7.tar.gz.sha256`，并核对结果等于上面的压缩包 sha256。
3. 解包后进入 `build/single_file_libs/`，运行：

   ```sh
   python3 -I combine.py -r ../../lib -x legacy/zstd_legacy.h -o zstddeclib.c zstddeclib-in.c
   ```

   该命令等同官方 `create_single_file_decoder.sh` 的合并一步。包内其他脚本无需运行。
4. 运行 `shasum -a 256 zstddeclib.c`，核对结果等于上面的 `zstddeclib.c` sha256。

## 编译说明

`zstddeclib.c` 第 47 行自带 `#define ZSTD_DISABLE_ASM 1`，无需额外编译宏。升级版本时须同时更新本文件的版本号与两个 sha256，并对照新版 `lib/zstd.h` 核对 `CZstd.h` 中的函数签名。

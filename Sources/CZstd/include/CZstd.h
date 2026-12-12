/*
 * CZstd：zstd v1.5.7 单文件解码器（zstddeclib.c）的最小公开头文件。
 * 只声明本项目用到的 4 个解码函数，签名与官方 lib/zstd.h（v1.5.7）一致；
 * 上游其余接口不对 Swift 暴露。来源与校验见同目标的 README.md。
 */
#ifndef CZSTD_H
#define CZSTD_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* 上游为宏 ZSTD_CONTENTSIZE_UNKNOWN (0ULL - 1) 与 ZSTD_CONTENTSIZE_ERROR (0ULL - 2)；
 * 改写成常量是因为 Swift 不导入这种带运算的宏。数值与上游相同。 */
static const unsigned long long CZSTD_CONTENTSIZE_UNKNOWN = 0ULL - 1;
static const unsigned long long CZSTD_CONTENTSIZE_ERROR = 0ULL - 2;

/* 单次解压一个或多个完整帧；返回写入 dst 的字节数，或错误码（用 ZSTD_isError 判定）。 */
size_t ZSTD_decompress(void* dst, size_t dstCapacity, const void* src, size_t compressedSize);

/* 第一个帧声明的解压后长度；未声明返回 CZSTD_CONTENTSIZE_UNKNOWN，头部非法返回 CZSTD_CONTENTSIZE_ERROR。 */
unsigned long long ZSTD_getFrameContentSize(const void* src, size_t srcSize);

/* src 起始处第一个完整帧的压缩长度；帧不完整或非法时返回错误码（用 ZSTD_isError 判定）。 */
size_t ZSTD_findFrameCompressedSize(const void* src, size_t srcSize);

/* 判断 size_t 返回值是否为错误码；非 0 表示错误。 */
unsigned ZSTD_isError(size_t result);

#ifdef __cplusplus
}
#endif

#endif /* CZSTD_H */

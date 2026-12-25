// ============================================================================
// YI 标准库 —— compress
//
// 子模块入口：import "compress" 时把 zip / tar / gzip / zstd / xz 子目录一并加载，
// 使 zip_* / TarWriter / gzip_* / zstd_* / xz_* 等接口继续通过 compress.* 访问。
//   * compress/zip/     ZIP 归档（deflate 动态压缩，不可压缩时退回存储）
//   * compress/tar/     tar（ustar）归档
//   * compress/gzip/    gzip 容器（RFC 1952）
//   * compress/zstd/    Zstandard（RFC 8878）子集
//   * compress/xz/      XZ 容器 + LZMA2 子集（CRC32 校验）
//   * deflate.y         DEFLATE 动态 Huffman 压缩/解压（根目录公共实现）
//   * rle.y / util.y    游程编码与辅助函数
// ============================================================================

import "compress/zip"
import "compress/tar"
import "compress/gzip"
import "compress/zstd"
import "compress/xz"

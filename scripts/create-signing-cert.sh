#!/bin/bash
# 为秒搜创建一个稳定的本地代码签名身份「MiaoFind Local Signing」。
#
# 为什么需要：ad-hoc 签名（codesign -s -）的指定要求就是二进制 cdhash，
# 每次重新编译 cdhash 都变，TCC 会把覆盖安装后的 App 当成新身份，
# 导致桌面/文稿/下载/完全磁盘访问等授权反复要求重新授予。
# 使用同一张自签证书签名后，指定要求稳定为证书指纹，授权可跨版本保留。
#
# 只需要运行一次；证书与私钥存入当前用户登录钥匙串，不联网、不含任何外部身份。
set -euo pipefail

NAME="MiaoFind Local Signing"
KC="$HOME/Library/Keychains/login.keychain-db"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CER_OUT="$ROOT/scripts/MiaoFind-Local-Signing.cer"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "==> 已存在可用签名身份：$NAME"
  exit 0
fi

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

echo "==> 生成自签证书（codeSigning EKU，10 年有效）"
# 兼容 macOS 自带 LibreSSL：不要使用 OpenSSL 3 的 -legacy 参数；
# p12 必须带非空密码，否则 macOS 钥匙串导入会报 MAC verification failed。
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$T/key.pem" -out "$T/cert.pem" -days 3650 \
  -subj "/CN=$NAME/O=MiaoFind/C=CN" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=codeSigning" 2>/dev/null

openssl pkcs12 -export -out "$T/cert.p12" \
  -inkey "$T/key.pem" -in "$T/cert.pem" -passout pass:mf-local-tmp

echo "==> 导入登录钥匙串（允许 codesign 访问私钥）"
# -A：允许所有应用访问该私钥，避免非交互构建时卡在钥匙串授权弹窗。
security import "$T/cert.p12" -k "$KC" -P mf-local-tmp -A >/dev/null

# 保存一份公钥证书，万一自动信任失败可双击手动信任
cp "$T/cert.pem" "$CER_OUT"

echo "==> 设置为受信任的代码签名证书（用户域）"
if security add-trusted-cert -p codeSign -k "$KC" "$T/cert.pem" 2>/dev/null; then
  echo "    信任设置成功"
else
  cat <<EOF

[需要手动点一次] 自动信任未完成（可能需要图形界面授权）。
证书公钥已保存到：$CER_OUT
请双击该文件加入钥匙串，然后在「钥匙串访问」中找到「${NAME}」：
  双击 → 信任 → 将「代码签名」设为「始终信任」，关闭窗口并输入密码确认。
完成后重新运行 ./build.sh。
EOF
  exit 2
fi

sleep 1
if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "==> 完成。现在运行 ./build.sh 将使用稳定证书签名。"
else
  echo "==> 证书已导入但暂未被识别为有效签名身份，请确认钥匙串中「${NAME}」的信任设置。" >&2
  exit 1
fi

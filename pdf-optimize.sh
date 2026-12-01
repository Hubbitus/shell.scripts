#!/usr/bin/env bash
#
# optimize.sh — сжатие сканированных PDF.
#
# Скрипт рассчитан на PDF, в котором каждая страница занята одним растровым изображением. Именно так выглядят сканы.
# Изображения перекодируются в JPEG с сохранением исходного разрешения, после чего страницы собираются заново в нормальный размер A4.
# Если в PDF есть встроенные шрифты, скрипт останавливается, потому что пересборка по растрам уничтожит текстовый слой.
#
# ImageMagick не используется намеренно.
# На Fedora 45 (ImageMagick 7.1.2-36 вместе с Ghostscript 10.07.1) утилиты magick и convert читают только первую страницу PDF, поэтому `convert in.pdf out.pdf` даёт файл из одной страницы.
# Разбор страниц здесь выполняет poppler (pdfimages), сборку — img2pdf, и обе утилиты обрабатывают документ целиком.
#
# Полная справка: ./optimize.sh --help

set -euo pipefail

PROG=$(basename "$0")
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

die() { printf '%s: %s\n' "$PROG" "$*" >&2; exit 1; }
warn() { printf '%s: %s\n' "$PROG" "$*" >&2; }

usage() {
  cat <<EOF
$PROG — сжатие сканированных PDF.

Скрипт рассчитан на PDF, в котором каждая страница занята одним растровым изображением.
Изображения перекодируются в JPEG, страницы собираются заново в нормальный размер (по умолчанию A4).
Файл со встроенными шрифтами скрипт не трогает, потому что пересборка по растрам уничтожит текстовый слой.

Использование:
  $PROG <вход.pdf> [ключи]

Ключи:
  -o, --out <файл>    путь результата, по умолчанию <вход>-optimized.pdf.
      --max-size <МБ> предел размера, под который подбираются настройки, по умолчанию 7.
      --dpi <N>       разрешение в пикселях на ширину A4, по умолчанию 250.
  -q, --quality <N>   начальное качество JPEG, по умолчанию 80.
      --pagesize <P>  размер страницы для img2pdf, по умолчанию A4.
      --gray          перевести изображения в оттенки серого.
      --force         сжимать даже файл со шрифтами.
      --keep          сохранить рабочий каталог .tmp/optimize.<pid>.
  -h, --help          показать эту справку.

Настройки понижаются по цепочке, пока результат не уложится в --max-size: сначала качество JPEG (от заданного до 60), затем разрешение (85% от заданного, 150 и 124 пикселя на ширину A4).
Код возврата 1 означает ошибку: файл не найден, не установлена зависимость, в PDF есть шрифты, формат страниц не поддерживается.
Код возврата 2 означает, что уложиться в предел не удалось.

Примеры:
  $PROG "скан.pdf"
  $PROG "скан.pdf" --max-size 3
  $PROG "скан.pdf" --dpi 200 --quality 75 --gray

Зависимости: poppler-utils (pdfimages, pdfinfo, pdffonts), img2pdf, python3 с библиотекой Pillow.
EOF
  exit "${1:-0}"
}

IN=""
OUT=""
MAX_SIZE_MB=7
DPI=250
QUALITY=80
PAGESIZE=A4
GRAY=0
FORCE=0
KEEP=0

while (($#)); do
  case "$1" in
    -h|--help) usage ;;
    -o|--out) OUT=${2:?ключ --out требует значения}; shift 2 ;;
    --max-size) MAX_SIZE_MB=${2:?ключ --max-size требует значения}; shift 2 ;;
    --dpi) DPI=${2:?ключ --dpi требует значения}; shift 2 ;;
    --quality|-q) QUALITY=${2:?ключ --quality требует значения}; shift 2 ;;
    --pagesize) PAGESIZE=${2:?ключ --pagesize требует значения}; shift 2 ;;
    --gray) GRAY=1; shift ;;
    --force) FORCE=1; shift ;;
    --keep) KEEP=1; shift ;;
    -*) die "неизвестный ключ: $1 (список ключей выводит --help)" ;;
    *) [[ -z $IN ]] || die "лишний аргумент: $1"; IN=$1; shift ;;
  esac
done

[[ -n $IN ]] || usage 1
[[ -f $IN ]] || die "файл не найден: $IN"
[[ -n $OUT ]] || OUT="${IN%.pdf}-optimized.pdf"
[[ $OUT != "$IN" ]] || die "выходной файл совпадает с входным, укажите другой путь через --out"

for bin in pdfimages pdfinfo pdffonts img2pdf python3; do
  command -v "$bin" >/dev/null || die "не найдена утилита $bin, установите соответствующий пакет"
done

orig_size=$(stat -c %s "$IN")
pages=$(pdfinfo "$IN" | awk '/^Pages:/ {print $2}')
(( pages > 0 )) || die "не удалось определить число страниц в файле $IN"

# Текстовый слой не восстановить из растра, поэтому такой файл без явного разрешения не трогаем.
if pdffonts "$IN" | awk 'NR>2 && NF {found=1} END {exit !found}'; then
  (( FORCE )) || die "в PDF есть встроенные шрифты, то есть текст или вектор. Пересборка по растрам уничтожит текстовый слой. Если это осознанное решение, повторите запуск с ключом --force."
fi

# Страницы, собранные из нескольких картинок, требуют ручного разбора: скрипт пересобирает по одной картинке на страницу.
img_count=$(pdfimages -list "$IN" | awk 'NR>2 && NF {n++} END {print n+0}')
(( img_count == pages )) || warn "изображений $img_count, а страниц $pages. Возможно, страницы составные, поэтому проверьте результат глазами (рабочий каталог сохранит ключ --keep)."

WORK="$SCRIPT_DIR/.tmp/optimize.$$"
cleanup() { (( KEEP )) || rm -rf "$WORK"; }
trap cleanup EXIT
mkdir -p "$WORK"

pdfimages -all "$IN" "$WORK/src" >/dev/null
mapfile -t SRCS < <(find "$WORK" -maxdepth 1 -name 'src-*' | sort)
[[ ${#SRCS[@]} -gt 0 ]] || die "в PDF не найдено ни одного растрового изображения, сжимать нечего"
(( ${#SRCS[@]} == pages )) || die "изображений ${#SRCS[@]}, а страниц $pages. Такой формат скрипт не поддерживает, нужен ручной разбор."

# Кодирует все страницы заново при заданных разрешении и качестве и печатает суммарный размер в байтах.
encode() {
  local dpi=$1 q=$2
  mkdir -p "$WORK/enc"
  python3 - "$WORK" "$dpi" "$q" "$GRAY" <<'PY'
import glob, os, sys
from PIL import Image

work, dpi, quality, gray = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4] == '1'
outdir = os.path.join(work, 'enc')
target_w = round(dpi * 8.2677)  # ширина A4 в дюймах, умноженная на dpi
total = 0
for i, src in enumerate(sorted(glob.glob(os.path.join(work, 'src-*'))), 1):
    im = Image.open(src)
    im.load()
    if gray and im.mode != 'L':
        im = im.convert('L')
    elif im.mode not in ('RGB', 'L'):
        im = im.convert('RGB')
    if im.width > target_w:
        im = im.resize((target_w, round(im.height * target_w / im.width)), Image.LANCZOS)
    out = os.path.join(outdir, f'page-{i:02d}.jpg')
    im.save(out, 'JPEG', quality=quality, optimize=True, progressive=True,
            subsampling=2, dpi=(dpi, dpi))
    total += os.path.getsize(out)
print(total)
PY
}

# Кандидаты перебираются от лучшего качества к худшему: сначала снижается качество JPEG, затем разрешение.
candidates() {
  local q d
  for q in "$QUALITY" 75 70 65 60; do echo "$DPI $q"; done
  d=$(( DPI * 85 / 100 ))
  for q in 80 75 70 65; do echo "$d $q"; done
  for q in 80 75 70 65; do echo "150 $q"; done
  for q in 80 75 70; do echo "124 $q"; done
}

limit=$(( MAX_SIZE_MB * 1024 * 1024 ))
best_total=""
best_dpi=""
best_q=""
while read -r d q; do
  total=$(encode "$d" "$q")
  warn "попытка: $d px на ширину A4, качество JPEG $q, результат $(awk -v b="$total" 'BEGIN{printf "%.2f", b/1048576}') МБ"
  best_total=$total best_dpi=$d best_q=$q
  (( total <= limit )) && break
done < <(candidates)

if (( best_total <= limit )); then
  ok=1
else
  ok=0
  warn "уложиться в ${MAX_SIZE_MB} МБ не удалось даже на самых мягких настройках"
fi

img2pdf --pagesize "$PAGESIZE" --fit into --output "$WORK/out.pdf" "$WORK"/enc/page-*.jpg

new_pages=$(pdfinfo "$WORK/out.pdf" | awk '/^Pages:/ {print $2}')
(( new_pages == pages )) || die "после сборки получилось страниц $new_pages вместо $pages, файл не записан"

mv -f "$WORK/out.pdf" "$OUT"
new_size=$(stat -c %s "$OUT")

if (( best_dpi < 150 )); then
  warn "итоговое разрешение $best_dpi ниже 150 пикселей на ширину A4, мелкий текст может пострадать"
fi

printf 'страниц:       %s\n' "$pages"
printf 'размер:        %s -> %s (%.1f%%)\n' \
  "$(numfmt --to=iec "$orig_size")" "$(numfmt --to=iec "$new_size")" \
  "$(awk -v a="$new_size" -v b="$orig_size" 'BEGIN{print a*100/b}')"
printf 'параметры:     %s px на ширину A4, качество JPEG %s, оттенки серого: %s, страница %s\n' \
  "$best_dpi" "$best_q" "$([[ ${GRAY} == 1 ]] && echo да || echo нет)" "$PAGESIZE"
printf 'предел:        %s МБ -> %s\n' "$MAX_SIZE_MB" "$([[ ${ok} == 1 ]] && echo уложились || echo превышен)"
printf 'файл:          %s\n' "$OUT"

(( ok )) || exit 2

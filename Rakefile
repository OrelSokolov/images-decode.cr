# Rakefile — images.cr benchmark orchestration.
#
#   rake bench:pictures   # (default) C (stb_image) vs Crystal on the
#                         # ~/Pictures JPEG corpus, target thumbnail
#                         # 256x256, per-file comparison table
#   rake bench:formats    # Crystal: multi-format decode of the synthetic
#                         # 6000x3000 corpus in bench_data/
#   rake bench:formats_c  # C reference (stb_image / qoi.h), same corpus,
#                         # same methodology
#   rake bench:compare    # run both above, join with tools/bench_compare.py
#                         # into a Crystal/C ratio table
#   rake bench:jpeg       # quick JPEG decode bench over test_data samples
#   rake bench:scaled     # scaled decode (thumbnail path) of a real photo
#   rake bench:corpus     # full test_data/*.jpg throughput
#
# bench_data/ must be generated first: python3 tools/gen_bench_images.py
#
# Environment knobs:
#   PICTURES=/path   corpus directory (default ~/Pictures)
#   TARGET=256       thumbnail target box (max_w/max_h)
#   ITERS=3          timed iterations per file per decoder
#   CRYSTAL=path     crystal compiler (default: first on PATH or
#                    /opt/homebrew/bin/crystal)

CRYSTAL = ENV["CRYSTAL"] ||
           ["crystal", "/opt/homebrew/bin/crystal", "/usr/local/bin/crystal"]
             .find { |c| File.executable?(c) }
raise "crystal compiler not found — set CRYSTAL=path" unless CRYSTAL

CC = ENV["CC"] || "cc"
PICTURES = ENV["PICTURES"] || File.expand_path("~/Pictures")
TARGET = (ENV["TARGET"] || "256").to_i
ITERS = (ENV["ITERS"] || "3").to_i
BUILD = "build"

directory BUILD

file "#{BUILD}/pictures_stb_bench" =>
      ["tools/pictures_stb_bench.c", BUILD] do |t|
  sh CC, "-O3", "-o", t.name, "tools/pictures_stb_bench.c"
end

file "#{BUILD}/pictures_bench" =>
      ["tools/pictures_bench.cr", BUILD] + Dir["src/jpeg/**/*.cr"] do |t|
  sh CRYSTAL, "build", "--release", "-o", t.name, "tools/pictures_bench.cr"
end

file "#{BUILD}/bench_formats_c" =>
      ["tools/bench_formats.c", BUILD] do |t|
  sh CC, "-O3", "-o", t.name, "tools/bench_formats.c"
end

file "#{BUILD}/bench_formats" =>
      ["tools/bench_formats.cr", BUILD] + Dir["src/**/*.cr"] do |t|
  sh CRYSTAL, "build", "--release", "-o", t.name, "tools/bench_formats.cr"
end

# Quick JPEG benches: script name -> rake task suffix + short description.
QUICK_BENCHES = {
  "bench"       => ["jpeg",   "quick JPEG decode bench over test_data samples"],
  "bench_scaled"=> ["scaled", "scaled decode (thumbnail path) of a real photo"],
  "bench_corpus"=> ["corpus", "full test_data/*.jpg decode throughput"],
}

QUICK_BENCHES.each do |script, (suffix, blurb)|
  bin = "#{BUILD}/#{script}"
  file bin => ["tools/#{script}.cr", BUILD] + Dir["src/**/*.cr"] do |t|
    sh CRYSTAL, "build", "--release", "-o", t.name, "tools/#{script}.cr"
  end
  desc blurb
  task "bench:#{suffix}" => bin do
    sh bin
  end
end

desc "Synthetic multi-format decode bench (Crystal) over bench_data/"
task "bench:formats" => "#{BUILD}/bench_formats" do
  raise "bench_data/ is empty — run: python3 tools/gen_bench_images.py" \
    if Dir["bench_data/*.{jpg,png,qoi,bmp,gif}"].empty?
  sh File.expand_path("#{BUILD}/bench_formats", __dir__)
end

desc "C reference (stb_image / qoi.h) multi-format decode bench"
task "bench:formats_c" => "#{BUILD}/bench_formats_c" do
  raise "bench_data/ is empty — run: python3 tools/gen_bench_images.py" \
    if Dir["bench_data/*.{jpg,png,qoi,bmp,gif}"].empty?
  sh File.expand_path("#{BUILD}/bench_formats_c", __dir__)
end

desc "Crystal vs C reference on bench_data/ — Crystal/C ratio table"
task "bench:compare" =>
      ["#{BUILD}/bench_formats", "#{BUILD}/bench_formats_c"] do
  raise "bench_data/ is empty — run: python3 tools/gen_bench_images.py" \
    if Dir["bench_data/*.{jpg,png,qoi,bmp,gif}"].empty?

  require "tempfile"
  c_out = Tempfile.new("bench_formats_c")
  cr_out = Tempfile.new("bench_formats_cr")
  begin
    sh "#{File.expand_path("#{BUILD}/bench_formats_c", __dir__)} > #{c_out.path}"
    sh "#{File.expand_path("#{BUILD}/bench_formats", __dir__)} > #{cr_out.path}"
    sh "python3 tools/bench_compare.py #{c_out.path} #{cr_out.path}"
  ensure
    c_out.close
    c_out.unlink
    cr_out.close
    cr_out.unlink
  end
end

def run_tsv(bin, *args)
  out = IO.popen([File.expand_path(bin, __dir__)] + args.map(&:to_s)) do |io|
    io.read
  end
  rows = {}
  out.each_line do |line|
    f = line.strip.split("\t")
    next if f.empty?
    rows[f[0]] = f[1..]
  end
  rows
end

desc "C (stb_image full decode) vs Crystal (full + scaled to TARGET) " \
     "on the Pictures JPEG corpus, per file"
task "bench:pictures" =>
     ["#{BUILD}/pictures_stb_bench", "#{BUILD}/pictures_bench"] do
  files = Dir.glob(%w[*.jpg *.jpeg *.JPG *.JPEG]
             .map { |e| File.join(PICTURES, e) }).uniq.sort
  raise "no JPEG files found in #{PICTURES}" if files.empty?

  puts "C (stb_image) vs Crystal — #{files.size} JPEGs from #{PICTURES}"
  puts "thumbnail target #{TARGET}x#{TARGET}, #{ITERS} timed iterations " \
       "(+1 warmup); ms per decode\n\n"

  c = run_tsv("#{BUILD}/pictures_stb_bench", ITERS, *files)
  cr = run_tsv("#{BUILD}/pictures_bench", ITERS, TARGET, *files)

  name_w = files.map { |f| File.basename(f).length }.max
  rows = []
  files.each do |f|
    cw, ch, cms = c[f] || %w[ERR ERR ERR]
    crf = cr[f]
    next rows << [File.basename(f), "decode failed", "", "", "", "", "", ""] if crf.nil? || cw == "ERR"
    fw, fh, full_ms, sc_ms, ow, oh = crf
    mp = (fw.to_f * fh.to_f / 1e6)
    full_r = cms.to_f / full_ms.to_f
    sc_r = cms.to_f / sc_ms.to_f
    rows << [File.basename(f), "#{cw}x#{ch}", format("%.1f", mp),
             format("%.1f", cms.to_f), format("%.1f", full_ms.to_f),
             format("%.1f", sc_ms.to_f), "#{ow}x#{oh}",
             format("%.2fx", full_r), format("%.2fx", sc_r)]
  end

  header = ["file", "dims", "MP", "stb", "crystal", "crystal",
            "thumb", "full", "thumb"]
  subheader = ["", "", "", "ms", "full ms", "256 ms", "out", "vs stb", "vs stb"]
  widths = 9.times.map do |i|
    ([header[i].length, subheader[i].length] + rows.map do |r|
      r[i].to_s.length
    end).max
  end

  line = ->(r) { r.each_with_index.map { |c, i| c.to_s.ljust(widths[i]) }.join("  ").rstrip }
  puts line.call(header)
  puts line.call(subheader)
  puts widths.map { |w| "-" * w }.join("  ")
  rows.each { |r| puts line.call(r) }

  good = rows.reject { |r| r[2] !~ /\A\d/ }
  unless good.empty?
    total_mp = good.sum { |r| r[2].to_f }
    stb_t = good.sum { |r| r[3].to_f }
    full_t = good.sum { |r| r[4].to_f }
    sc_t = good.sum { |r| r[5].to_f }
    gmean = lambda do |i|
      Math.exp(good.sum { |r| Math.log(r[i].to_f) } / good.size)
    end
    puts
    puts format("%d files, %.1f MP total", good.size, total_mp)
    puts format("stb_image (C, full decode):    %8.0f ms total, %7.1f MP/s",
                stb_t, total_mp / (stb_t / 1000))
    puts format("images.cr full decode:         %8.0f ms total, %7.1f MP/s   geomean %.2fx",
                full_t, total_mp / (full_t / 1000), gmean.call(7))
    puts format("images.cr scaled to #{TARGET}:        %8.0f ms total, %7.1f MP/s (source)  geomean %.2fx",
                sc_t, total_mp / (sc_t / 1000), gmean.call(8))
  end
  bad = rows.size - good.size
  puts "\n#{bad} file(s) failed to decode" if bad > 0
end

task default: "bench:pictures"

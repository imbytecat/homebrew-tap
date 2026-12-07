# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "tmpdir"
require "uri"

module CaskBumper
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  WORKER_BASE = "https://homebrew-proxy.imbytecat.workers.dev"

  # Subclasses override #upstream (returns at least { version: } plus optional
  # md5: / url: / other per-vendor keys) plus either #worker_path (vendor
  # requires CAPTCHA-proxied download) or #download_url (vendor exposes a
  # public CDN URL that brew can hit directly). Optional hooks:
  # * #validate_download(path) for per-vendor post-download checks (nested
  #   archive structure, pkg postinstall script audit, etc.)
  # * #cask_url_after_bump returns the URL line to write into the cask;
  #   default leaves the template unchanged. Override when bump must also
  #   rewrite non-version placeholders (e.g. UGREEN's pinned vendor `id=`).
  class Bumper
    def initialize(name)
      @name = name
      @cask_path = File.join(REPO_ROOT, "Casks/#{name}.rb")
      abort "Cask not found: #{@cask_path}" unless File.file?(@cask_path)
    end

    def run
      download_url
      info = upstream
      version = info.fetch(:version)
      current = current_cask_version
      if current == version && cask_url_template == cask_url_after_bump
        warn "[#{@name}] already at #{version}"
        return
      end
      warn "[#{@name}] bump #{current} -> #{version}"

      sha = download_and_sha256(expected_md5: info[:md5])
      rewrite_cask(version: version, sha256: sha)
      warn "[#{@name}] wrote #{@cask_path}"
    end

    private

    def worker_path
      nil
    end

    def upstream
      raise NotImplementedError
    end

    def download_url
      path = worker_path || raise(NotImplementedError, "override #worker_path or #download_url")
      template = cask_url_template
      unless template.start_with?(WORKER_BASE)
        abort "cask URL must start with #{WORKER_BASE} for proxied casks: #{template}"
      end
      "#{WORKER_BASE}#{path}"
    end

    def current_cask_version
      File.read(@cask_path)[/^\s*version\s+"([^"]+)"/, 1]
    end

    def cask_url_template
      template = File.read(@cask_path)[/^\s*url\s+"([^"]+)"/, 1] || abort("can't read url from #{@cask_path}")
      abort "cask URL must interpolate version: #{template}" unless template.match?(/\#\{version[.\w]*\}/)
      template
    end

    def cask_url_after_bump
      cask_url_template
    end

    def download_and_sha256(expected_md5: nil)
      Dir.mktmpdir("#{@name}-bump-") do |tmp|
        dest = File.join(tmp, "download")
        warn "[#{@name}] GET #{download_url}"
        unless system("curl", "-fL", "--retry", "3",
                      "--connect-timeout", "15",
                      "--max-time", "900", "--retry-max-time", "900",
                      "-o", dest, download_url)
          abort "curl failed"
        end

        if expected_md5
          actual = Digest::MD5.file(dest).hexdigest
          abort "md5 mismatch: got #{actual}, expected #{expected_md5}" if actual != expected_md5
        end

        validate_download(dest)
        Digest::SHA256.file(dest).hexdigest
      end
    end

    def validate_download(_path); end

    def rewrite_cask(version:, sha256:)
      cask = File.read(@cask_path)
      new_url = cask_url_after_bump
      replace!(cask, /^(\s*url\s+)"[^"]+"/, "\\1\"#{new_url}\"", "url")
      replace!(cask, /^(\s*version\s+)"[^"]+"/, "\\1\"#{version}\"", "version")
      replace!(cask, /^(\s*sha256\s+)"[0-9a-f]{64}"/, "\\1\"#{sha256}\"", "sha256")
      File.write(@cask_path, cask)
    end

    def replace!(cask, pattern, replacement, label)
      return if cask.sub!(pattern, replacement)

      abort "rewrite_cask: #{label} line did not match in #{@cask_path}"
    end

    def fetch_json(url)
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 15
      http.read_timeout = 30
      req = Net::HTTP::Get.new(uri.request_uri)
      req["User-Agent"] = "homebrew-tap-bumper/1.0"
      req["Accept"] = "application/json"
      token = github_api_token(uri)
      req["Authorization"] = "Bearer #{token}" if token
      res = http.request(req)
      body_preview = res.body[0, 200]
      abort "HTTP #{res.code} #{url}: #{body_preview}" unless res.is_a?(Net::HTTPSuccess)
      JSON.parse(res.body)
    end

    def github_api_token(uri)
      return if uri.host != "api.github.com"

      ENV.values_at("GITHUB_TOKEN", "GH_TOKEN", "HOMEBREW_GITHUB_API_TOKEN").compact.reject(&:empty?).first
    end

    def fetch_redirect_location(url)
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 15
      http.read_timeout = 30
      req = Net::HTTP::Head.new(uri.request_uri)
      req["User-Agent"] = "homebrew-tap-bumper/1.0"
      res = http.request(req)
      abort "expected redirect from #{url}, got HTTP #{res.code}" unless res.is_a?(Net::HTTPRedirection)
      res["location"] || abort("missing Location header from #{url}")
    end
  end
end

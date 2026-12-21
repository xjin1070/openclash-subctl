#!/usr/bin/env ruby
# frozen_string_literal: true
# Portable multi-subscription merger for OpenClash (Mihomo / clash_meta).
# Merges enabled YAML subscriptions, deduplicates proxies by connection parameters,
# filters info pseudo-nodes, applies exclude list, and builds optional nested preset groups.

require 'yaml'
require 'digest/sha2'

File.umask(0077)

INFO_RE = /剩余流量|重置|套餐|到期|过期|工单|频道|官网|网址|客服|防失联|公告|流量：|Traffic|Expire|Remaining|更新订阅/i

def canonical(v)
  case v
  when Hash then v.keys.sort_by(&:to_s).map { |k| [k, canonical(v[k])] }.to_h
  when Array then v.map { |x| canonical(x) }
  else v
  end
end

def proxy_identity(p)
  Digest::SHA256.hexdigest(canonical(p.reject { |k, _| k == 'name' }).inspect)
end

def load_presets(path)
  defaults = {
    'ENABLE_AI' => true,
    'ENABLE_GOOGLE' => true,
    'ENABLE_APPLE' => true,
    'ENABLE_STREAMING' => true,
    'ENABLE_MINECRAFT' => true,
    'ENABLE_SOCIAL' => true
  }
  return defaults unless path && File.file?(path)

  File.readlines(path, chomp: true).each do |line|
    s = line.strip
    next if s.empty? || s.start_with?('#')
    next unless s =~ /\A(ENABLE_[A-Z_]+)\s*=\s*([01])\z/

    defaults[$1] = ($2 == '1')
  end
  defaults
end

def build_preset_rules(presets)
  rules = []
  if presets['ENABLE_AI']
    %w[openai.com chatgpt.com oaistatic.com oaiusercontent.com sora.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},OpenAI" }
    %w[x.ai grok.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},Grok" }
    %w[aistudio.google.com gemini.google.com makersuite.google.com alkalimakersuite-pa.clients6.google.com generativelanguage.googleapis.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},Gemini" }
    %w[anthropic.com claudeusercontent.com claude.com claude.ai].each { |d| rules << "DOMAIN-SUFFIX,#{d},Claude" }
    rules << 'DOMAIN-KEYWORD,anthropic,Claude'
    rules << 'DOMAIN-KEYWORD,openai,OpenAI'
  end

  if presets['ENABLE_APPLE']
    rules << 'DOMAIN-SUFFIX,iosapps.itunes.apple.com,APP Store'
    %w[
      apps.apple.com itunes.apple.com blobstore.apple.com apple-mapkit.com
      itunes.com appstore.com apple-dns.net cdn-apple.com aaplimg.com
      mzstatic.com apple-cloudkit.com icloud-content.com icloud.com apple.com
    ].each { |d| rules << "DOMAIN-SUFFIX,#{d},Apple" }
  end

  if presets['ENABLE_GOOGLE']
    %w[
      dl.google.com gvt1.com gvt2.com play.googleapis.com play-fe.googleapis.com
      android.clients.google.com android.apis.google.com
    ].each { |d| rules << "DOMAIN-SUFFIX,#{d},谷歌下载" }
  end

  if presets['ENABLE_STREAMING']
    %w[googlevideo.com youtube.com youtubei.googleapis.com yt3.ggpht.com youtu.be ytimg.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},YouTube" }
    rules << 'DOMAIN-KEYWORD,youtube,YouTube'
    %w[netflix.com netflix.net nflxvideo.net nflximg.net nflximg.com nflxext.com nflxso.net].each { |d| rules << "DOMAIN-SUFFIX,#{d},Netflix" }
    rules << 'DOMAIN-KEYWORD,netflix,Netflix'
    %w[disneyplus.com disney-plus.net bamgrid.com dssott.com disneystreaming.com cdn.registerdisney.go.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},Disney+" }
    %w[spotify.com scdn.co spotifycdn.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},Spotify" }
    rules << 'DOMAIN-KEYWORD,spotify,Spotify'
    %w[tiktok.com tiktokv.com tiktokcdn.com tiktokcdn-us.com tiktokcdn-eu.com byteoversea.com ibytedtos.com ttwstatic.com musically.com musical.ly].each { |d| rules << "DOMAIN-SUFFIX,#{d},Tiktok" }
    %w[max.com hbomax.com primevideo.com twitch.tv gamer.com.tw].each { |d| rules << "DOMAIN-SUFFIX,#{d},流媒体默认" }
  end

  if presets['ENABLE_GOOGLE']
    %w[google.com google.com.hk googleapis.com gstatic.com googleusercontent.com withgoogle.com].each { |d| rules << "DOMAIN-SUFFIX,#{d},谷歌服务" }
  end

  if presets['ENABLE_SOCIAL']
    %w[t.me telegram.org telegram.me td.org t.co].each { |d| rules << "DOMAIN-SUFFIX,#{d},Telegram" }
    %w[github.com githubusercontent.com githubassets.com github.io].each { |d| rules << "DOMAIN-SUFFIX,#{d},Github" }
  end

  if presets['ENABLE_MINECRAFT']
    %w[
      minecraft.net minecraftservices.com minecraft-services.net mojang.com
      minecraftshop.com xboxlive.com xboxservices.com playfabapi.com
    ].each { |d| rules << "DOMAIN-SUFFIX,#{d},Minecraft" }
  end

  rules.uniq
end

def remap_base_rules(base_rules, valid_groups)
  builtin = %w[DIRECT REJECT REJECT-DROP PASS]
  valid = valid_groups.to_h { |g| [g, true] }
  out = []
  Array(base_rules).each do |r|
    s = r.to_s.strip
    next if s.empty?

    parts = s.split(',')
    if parts.length >= 2
      # Rule format: TYPE,PAYLOAD,TARGET[,no-resolve] or MATCH,TARGET
      target_idx = parts[0].upcase == 'MATCH' ? 1 : 2
      if parts[target_idx]
        t = parts[target_idx]
        unless builtin.include?(t) || valid[t]
          parts[target_idx] = '主策略'
          s = parts.join(',')
        end
      end
    end
    out << s
  end
  out << 'MATCH,主策略' unless out.any? { |r| r.start_with?('MATCH,') }
  out
end

def main
  sources_list, out_yaml, out_map, exclude_file, presets_file = ARGV
  if !sources_list || !out_yaml || !out_map
    warn 'Usage: subctl_merge.rb <sources_list> <out_yaml> <out_map> [exclude_file] [presets_conf]'
    exit 2
  end

  source_files = File.readlines(sources_list, chomp: true).reject(&:empty?).uniq
  if source_files.empty?
    warn 'No enabled subscription source files found'
    exit 3
  end

  excluded = (exclude_file && File.file?(exclude_file)) ?
    File.readlines(exclude_file, chomp: true).map(&:strip).reject(&:empty?).to_h { |x| [x, true] } : {}
  presets = load_presets(presets_file)

  base_doc = nil
  pool = {}
  raw_total = 0
  used_names = {}

  source_files.each_with_index do |sf, idx|
    unless File.file?(sf)
      warn "Missing source file: #{sf}"
      exit 3
    end
    doc = YAML.safe_load_file(sf, aliases: true)
    next unless doc.is_a?(Hash) && doc['proxies'].is_a?(Array) && !doc['proxies'].empty?

    base_doc ||= doc
    slot = idx + 1
    doc['proxies'].each do |p|
      next unless p.is_a?(Hash) && p['name'].is_a?(String) && !p['name'].strip.empty?
      next if p['dialer-proxy']

      raw_total += 1
      key = proxy_identity(p)
      next if pool.key?(key)

      clean_label = p['name'].gsub(/[\r\n|]/, ' ').strip
      name = "[S#{slot}] #{clean_label}"
      name = "#{name} ##{key[0, 6]}" if used_names[name]
      used_names[name] = true
      pool[key] = [p.merge('name' => name), sf]
    end
  end

  if pool.empty? || !base_doc
    warn 'No valid proxies found in enabled subscriptions'
    exit 3
  end

  active_entries = pool.values.reject { |p, _| excluded[p['name']] || p['name'].match?(INFO_RE) }
  if active_entries.empty?
    warn 'All proxies were filtered or excluded'
    exit 3
  end

  proxies = active_entries.map(&:first)
  node_names = proxies.map { |p| p['name'] }

  url_test_cfg = {
    'type' => 'url-test',
    'url' => 'http://www.gstatic.com/generate_204',
    'interval' => 300,
    'tolerance' => 50
  }
  fallback_cfg = {
    'type' => 'fallback',
    'url' => 'http://www.gstatic.com/generate_204',
    'interval' => 300
  }

  groups = [
    { 'name' => '主策略', 'type' => 'select', 'proxies' => %w[DIRECT 自动选择 故障转移 手动选择] },
    url_test_cfg.merge('name' => '自动选择', 'proxies' => node_names.dup),
    fallback_cfg.merge('name' => '故障转移', 'proxies' => node_names.dup),
    { 'name' => '手动选择', 'type' => 'select', 'proxies' => ['DIRECT'] + node_names }
  ]

  if presets['ENABLE_AI']
    groups << { 'name' => 'AI 默认', 'type' => 'select', 'proxies' => %w[DIRECT 手动选择 自动选择 故障转移] + node_names }
    %w[OpenAI Claude Gemini Grok].each do |g|
      groups << { 'name' => g, 'type' => 'select', 'proxies' => ['DIRECT', 'AI 默认', '手动选择', '自动选择', '故障转移'] + node_names }
    end
  end

  if presets['ENABLE_GOOGLE']
    groups << { 'name' => '谷歌服务', 'type' => 'select', 'proxies' => %w[DIRECT 手动选择 自动选择 故障转移] + node_names }
    groups << { 'name' => '谷歌下载', 'type' => 'select', 'proxies' => %w[DIRECT 谷歌服务 手动选择 自动选择 故障转移] + node_names }
  end

  if presets['ENABLE_APPLE']
    groups << { 'name' => 'Apple', 'type' => 'select', 'proxies' => %w[DIRECT 自动选择 故障转移] + node_names }
    groups << { 'name' => 'APP Store', 'type' => 'select', 'proxies' => %w[DIRECT 自动选择 故障转移] + node_names }
  end

  if presets['ENABLE_STREAMING']
    groups << { 'name' => '流媒体默认', 'type' => 'select', 'proxies' => %w[DIRECT 手动选择 自动选择 故障转移] + node_names }
    %w[YouTube Netflix Disney+ Spotify Tiktok].each do |g|
      groups << { 'name' => g, 'type' => 'select', 'proxies' => ['DIRECT', '流媒体默认', '手动选择', '自动选择', '故障转移'] + node_names }
    end
  end

  if presets['ENABLE_SOCIAL']
    %w[Telegram Github].each do |g|
      groups << { 'name' => g, 'type' => 'select', 'proxies' => %w[DIRECT 手动选择 自动选择 故障转移] + node_names }
    end
  end

  if presets['ENABLE_MINECRAFT']
    groups << { 'name' => 'Minecraft', 'type' => 'select', 'proxies' => %w[DIRECT 手动选择 自动选择 故障转移] + node_names }
  end

  group_names = groups.map { |g| g['name'] }
  preset_rules = build_preset_rules(presets)
  base_rules = remap_base_rules(base_doc['rules'], group_names)
  final_rules = (preset_rules + base_rules).uniq

  merged = base_doc.reject { |k, _| %w[proxy-providers rule-providers].include?(k) }
  merged['mode'] ||= 'rule'
  merged['proxies'] = proxies
  merged['proxy-groups'] = groups
  merged['rules'] = final_rules

  File.write(out_yaml, YAML.dump(merged))
  File.write(out_map, pool.values.map { |p, sf| "#{p['name']}|#{sf}\n" }.join)

  puts "sources=#{source_files.size} raw=#{raw_total} unique=#{pool.size} active=#{proxies.size} excluded=#{excluded.size} groups=#{groups.size} rules=#{final_rules.size}"
end

main

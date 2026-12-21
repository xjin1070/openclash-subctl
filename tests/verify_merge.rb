#!/usr/bin/env ruby
# frozen_string_literal: true
# Synthetic offline test for subctl_merge.rb (uses RFC 5737 test IPs, zero real data, OpenWrt Ruby compatible).

require 'yaml'

ROOT = File.expand_path('..', __dir__)
MERGE_RB = File.join(ROOT, 'files/usr/share/openclash/subctl_merge.rb')

def assert(cond, msg)
  raise "ASSERTION FAILED: #{msg}" unless cond
end

def first_match(rules, domain)
  rules.each do |r|
    parts = r.split(',')
    type = parts[0]
    payload = parts[1]
    target = type == 'MATCH' ? parts[1] : parts[2]
    case type
    when 'DOMAIN'
      return target if domain == payload
    when 'DOMAIN-SUFFIX'
      return target if domain == payload || domain.end_with?(".#{payload}")
    when 'DOMAIN-KEYWORD'
      return target if domain.include?(payload)
    when 'MATCH'
      return target
    end
  end
  nil
end

dir = "/tmp/subctl-test-#{Process.pid}"
Dir.mkdir(dir, 0700)
begin
  s1 = File.join(dir, 'sub_a.yaml')
  s2 = File.join(dir, 'sub_b.yaml')
  File.write(s1, YAML.dump({
    'mixed-port' => 7893,
    'mode' => 'rule',
    'proxies' => [
      { 'name' => '剩余流量：100GB', 'type' => 'ss', 'server' => '198.51.100.1', 'port' => 443, 'cipher' => 'aes-128-gcm', 'password' => 'demo' },
      { 'name' => 'Japan 01', 'type' => 'ss', 'server' => '198.51.100.10', 'port' => 443, 'cipher' => 'aes-128-gcm', 'password' => 'demo1' },
      { 'name' => 'Singapore 01', 'type' => 'ss', 'server' => '198.51.100.11', 'port' => 443, 'cipher' => 'aes-128-gcm', 'password' => 'demo2' }
    ],
    'proxy-groups' => [{ 'name' => 'Proxy', 'type' => 'select', 'proxies' => ['Japan 01', 'Singapore 01'] }],
    'rules' => ['DOMAIN-SUFFIX,cn,DIRECT', 'MATCH,Proxy']
  }))
  File.write(s2, YAML.dump({
    'proxies' => [
      { 'name' => 'JP-Dup', 'type' => 'ss', 'server' => '198.51.100.10', 'port' => 443, 'cipher' => 'aes-128-gcm', 'password' => 'demo1' },
      { 'name' => 'US 01', 'type' => 'ss', 'server' => '198.51.100.12', 'port' => 443, 'cipher' => 'aes-128-gcm', 'password' => 'demo3' },
      { 'name' => 'Excluded Node', 'type' => 'ss', 'server' => '198.51.100.13', 'port' => 443, 'cipher' => 'aes-128-gcm', 'password' => 'demo4' }
    ]
  }))

  sources = File.join(dir, 'sources.txt')
  File.write(sources, "#{s1}\n#{s2}\n")
  excl = File.join(dir, 'exclude.txt')
  File.write(excl, "[S2] Excluded Node\n")

  # Test 1: all presets
  out_all = File.join(dir, 'merged_all.yaml')
  map_all = File.join(dir, 'merged_all.map')
  assert(system('ruby', MERGE_RB, sources, out_all, map_all, excl, File.join(ROOT, 'config/subctl_presets.conf.example')), 'all presets failed')
  doc = YAML.safe_load_file(out_all, aliases: true)
  names = doc['proxies'].map { |p| p['name'] }
  assert(names == ['[S1] Japan 01', '[S1] Singapore 01', '[S2] US 01'], "unexpected proxies: #{names.inspect}")

  groups = doc['proxy-groups'].to_h { |g| [g['name'], g] }
  ['主策略', '自动选择', '故障转移', '手动选择', 'AI 默认', 'OpenAI', 'Claude', 'Gemini', 'Grok',
   '谷歌服务', '谷歌下载', 'Apple', 'APP Store', '流媒体默认', 'YouTube', 'Netflix', 'Disney+', 'Spotify', 'Tiktok',
   'Telegram', 'Github', 'Minecraft'].each do |g|
    assert(groups.key?(g), "missing group: #{g}")
  end

  rules = doc['rules']
  assert(first_match(rules, 'chatgpt.com') == 'OpenAI', 'chatgpt.com')
  assert(first_match(rules, 'claude.ai') == 'Claude', 'claude.ai')
  assert(first_match(rules, 'gemini.google.com') == 'Gemini', 'gemini.google.com')
  assert(first_match(rules, 'youtubei.googleapis.com') == 'YouTube', 'youtubei.googleapis.com')
  assert(first_match(rules, 'googlevideo.com') == 'YouTube', 'googlevideo.com')
  assert(first_match(rules, 'www.netflix.com') == 'Netflix', 'www.netflix.com')
  assert(first_match(rules, 'www.disneyplus.com') == 'Disney+', 'www.disneyplus.com')
  assert(first_match(rules, 'iosapps.itunes.apple.com') == 'APP Store', 'iosapps.itunes.apple.com')
  assert(first_match(rules, 'icloud.com') == 'Apple', 'icloud.com')
  assert(first_match(rules, 'dl.google.com') == '谷歌下载', 'dl.google.com')
  assert(first_match(rules, 'www.google.com') == '谷歌服务', 'www.google.com')
  assert(first_match(rules, 'minecraft.net') == 'Minecraft', 'minecraft.net')
  assert(first_match(rules, 'example.com') == '主策略', 'fallback MATCH')
  puts 'TEST_ALL_PRESETS_OK'

  # Test 2: basic presets
  basic_conf = File.join(dir, 'basic.conf')
  File.write(basic_conf, File.read(File.join(ROOT, 'config/subctl_presets.conf.example')).gsub('=1', '=0'))
  out_basic = File.join(dir, 'merged_basic.yaml')
  map_basic = File.join(dir, 'merged_basic.map')
  assert(system('ruby', MERGE_RB, sources, out_basic, map_basic, excl, basic_conf), 'basic presets failed')
  doc2 = YAML.safe_load_file(out_basic, aliases: true)
  gnames2 = doc2['proxy-groups'].map { |g| g['name'] }
  assert(gnames2 == %w[主策略 自动选择 故障转移 手动选择], "unexpected basic groups: #{gnames2.inspect}")
  puts 'TEST_BASIC_PRESETS_OK'
ensure
  Dir.glob("#{dir}/*").each { |f| File.unlink(f) if File.file?(f) }
  Dir.rmdir(dir) if Dir.exist?(dir)
end

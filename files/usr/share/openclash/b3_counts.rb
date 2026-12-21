# Read only. Match the B1/B2 node identity and never print node definitions.
require 'yaml'
require 'digest/sha2'

def canonical(value)
  case value
  when Hash then value.keys.sort_by(&:to_s).to_h { |k| [k, canonical(value[k])] }
  when Array then value.map { |v| canonical(v) }
  else value
  end
end

seen = {}
valid = true
count = 0
ARGV.each_slice(2) do |enabled, path|
  begin
    raise unless File.file?(path) && !File.symlink?(path)
    nodes = YAML.safe_load_file(path, aliases: true).fetch('proxies')
    raise unless nodes.is_a?(Array) && nodes.all? { |n| n.is_a?(Hash) && n['name'].is_a?(String) && n['type'].is_a?(String) }
    if enabled == '1'
      raise if nodes.empty?
      count += 1
      nodes.each { |n| seen[Digest::SHA256.hexdigest(canonical(n.except('name')).inspect)] = true }
    end
    puts nodes.length
  rescue StandardError
    valid = false if enabled == '1'
    puts(-1)
  end
end
puts(valid && count.positive? ? seen.size : -1)

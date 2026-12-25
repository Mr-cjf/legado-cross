import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/agent_model_config.dart';

void main() {
  group('normalizedModelBaseUrl', () {
    test('空值与纯空白等价为空字符串', () {
      expect(normalizedModelBaseUrl(null), '');
      expect(normalizedModelBaseUrl(''), '');
      expect(normalizedModelBaseUrl('   '), '');
    });

    test('域名大小写、默认端口与尾斜杠视为等价', () {
      expect(
        normalizedModelBaseUrl('https://API.Example.COM/'),
        normalizedModelBaseUrl('https://api.example.com'),
      );
      expect(
        normalizedModelBaseUrl('https://api.example.com:443/'),
        'https://api.example.com',
      );
      expect(
        normalizedModelBaseUrl('http://api.example.com:80'),
        'http://api.example.com',
      );
      expect(
        normalizedModelBaseUrl('https://api.example.com:443//'),
        'https://api.example.com',
      );
    });

    test('scheme、host、非默认端口与路径不同则不相等', () {
      expect(
        normalizedModelBaseUrl('https://api.example.com'),
        isNot(normalizedModelBaseUrl('http://api.example.com')),
      );
      expect(
        normalizedModelBaseUrl('https://api.example.com'),
        isNot(normalizedModelBaseUrl('https://other.example.com')),
      );
      expect(
        normalizedModelBaseUrl('https://api.example.com:443'),
        isNot(normalizedModelBaseUrl('https://api.example.com:8443')),
      );
      expect(
        normalizedModelBaseUrl('https://api.example.com/a'),
        isNot(normalizedModelBaseUrl('https://api.example.com/b')),
      );
    });
  });

  group('modelEndpointChanged', () {
    test('provider 或服务根地址变化返回 true，仅改 model 名返回 false', () {
      const base = AgentModelConfig(
        provider: 'openrouter',
        model: 'x/y',
        baseURL: 'https://API.Example.com/',
      );
      expect(
        modelEndpointChanged(
          base,
          const AgentModelConfig(
            provider: '  openrouter ',
            model: 'x/y-pro',
            baseURL: 'https://api.example.com:443',
          ),
        ),
        isFalse,
      );
      expect(
        modelEndpointChanged(
          base,
          const AgentModelConfig(
            provider: 'anthropic',
            model: 'x/y',
            baseURL: 'https://api.example.com',
          ),
        ),
        isTrue,
      );
      expect(
        modelEndpointChanged(
          base,
          const AgentModelConfig(
            provider: 'openrouter',
            model: 'x/y',
            baseURL: 'http://api.example.com',
          ),
        ),
        isTrue,
      );
      expect(
        modelEndpointChanged(
          base,
          const AgentModelConfig(
            provider: 'openrouter',
            model: 'x/y',
            baseURL: 'https://api.example.com:8443',
          ),
        ),
        isTrue,
      );
      expect(
        modelEndpointChanged(
          base,
          const AgentModelConfig(provider: 'openrouter', model: 'x/y'),
        ),
        isTrue,
      );
    });
  });
}

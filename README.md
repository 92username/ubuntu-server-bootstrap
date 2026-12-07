# Ubuntu Server 24.04 Bootstrap

Instalador não interativo para uma instalação nova de Ubuntu Server 24.04 LTS. Instala os 22 aplicativos da lista, usa repositórios oficiais para Docker/Tailscale, mostra etapas coloridas e gera relatório por aplicativo, diagnósticos e tempo total.

## Executar na máquina nova

Se o Git ainda não estiver instalado:

```bash
sudo apt-get update && sudo apt-get install -y git
```

Depois:

```bash
git clone https://github.com/92username/ubuntu-server-bootstrap.git
cd ubuntu-server-bootstrap
sudo bash install.sh
```

Precisa de internet, sudo/root, espaço livre para os pacotes e Ubuntu 24.04. O script rejeita outras versões/distribuições antes de instalar qualquer coisa. Não é necessário fornecer tokens ou senhas ao script; apenas a senha normal do sudo, se solicitada pelo próprio sudo.

Para também testar o Docker baixando e executando um container:

```bash
sudo bash install.sh --docker-smoke-test
```

## O que instala

| Aplicativo | Pacote(s) |
|---|---|
| Docker Engine | docker-ce, docker-ce-cli, containerd.io |
| Docker Compose Plugin | docker-compose-plugin (`docker compose`, não o binário legado) |
| OpenSSH Server | openssh-server |
| Tailscale | tailscale |
| UFW | ufw |
| Git | git |
| FFmpeg | ffmpeg |
| ALSA Utils | alsa-utils |
| Python 3 pip | python3-pip |
| Python 3 venv | python3-venv |
| htop | htop |
| btop | btop |
| lm-sensors | lm-sensors |
| smartmontools | smartmontools |
| tmux | tmux |
| jq | jq |
| rsync | rsync |
| USB Utils | usbutils |
| ethtool | ethtool |
| iotop | iotop |
| ncdu | ncdu |
| iperf3 | iperf3 |

Também instala dependências necessárias (como ca-certificates, curl e software-properties-common) e habilita o repositório Ubuntu Universe. Não instala o Docker Desktop, não usa `curl | sh` e não executa `pip install` global. Usa as versões disponíveis nos repositórios no momento da execução; não fixa versões.

## Relatórios e tempo total

Cada execução cria um diretório exclusivo, exibido no início e no fim:

```text
/var/log/ubuntu-server-bootstrap/AAAAMMDD-HHMMSS-PID/
  install.log       Saída completa, com data/hora de início de cada etapa.
  errors.log        Saída completa das etapas que retornaram erro e seus exit codes.
  failed-apps.log   Aplicativos com falhas e motivos; indica quando não há falhas.
  summary.log       Resultado dos 22 aplicativos, início, fim e duração total.
  results.tsv       Aplicativo, status, versão dos pacotes e motivo (planilha/tabulação).
  steps/            Um arquivo por etapa, para diagnóstico direcionado.
```

Os arquivos não contêm códigos de cor. Logs têm acesso restrito ao root; abra com `sudo less /caminho/do/arquivo`. Para acompanhar downloads enquanto uma etapa roda, use outro terminal com `sudo tail -f /caminho/exibido/steps/NNNN.log` (o arquivo da etapa mais recente). O terminal principal exibe início e resultado de cada etapa, não todo o ruído do APT.

O cronômetro inclui as etapas do instalador, downloads, instalação e verificações. Não inclui instalar o Git para fazer o clone, o próprio clone ou o tempo digitando a senha do sudo antes de iniciar. A duração real depende da conexão e do hardware e será calculada na máquina, não estimada.

`FALHOU` pode significar pacote não instalado, falha no serviço ou falha no teste adicional. O motivo diferencia esses casos e aponta o diagnóstico completo. Não finge que um pacote foi instalado só porque o comando terminou: confirma o estado pelo dpkg. Docker Compose também é verificado por `docker compose version`. No modo normal, Docker, SSH e tailscaled precisam ficar ativos e habilitados.

Uma falha individual não impede os demais aplicativos. Falhas nas dependências iniciais/índices Ubuntu encerram a execução com relatório dos itens não processados. Os índices externos são atualizados separadamente: uma falha no Tailscale não impede instalar o Docker, nem vice-versa. Downloads e APT têm tentativas automáticas; o APT espera até 180 segundos por um lock ocupado. Não apaga locks do APT.

Códigos de saída:

- `0`: todos os 22 itens passaram nas verificações aplicáveis.
- `1`: instalação incompleta ou serviço/teste falhou.
- `74`: falha de escrita nos logs/relatórios (por exemplo, disco cheio).
- `130` / `143`: execução interrompida por SIGINT / SIGTERM após iniciar os logs.
- `2`: uso inválido, falta de root, SO incompatível, outro instalador ativo ou diretório de logs já existente.

## Segurança e decisões intencionais

- Habilita e inicia Docker, OpenSSH e tailscaled via systemd. Não troca porta, configuração nem autenticação do SSH. A instalação do OpenSSH cria as chaves de host quando necessário.
- UFW é instalado, mas o instalador não o ativa nem altera suas regras. Isso evita bloquear seu acesso remoto. Pacotes novos têm seus defaults; regras/estado existentes não são reconfigurados pelo script.
- Docker pode publicar portas que contornam o UFW. Instalar UFW não torna os containers automaticamente protegidos; revise a publicação de portas e a documentação oficial antes de expor serviços.
- O daemon do Tailscale inicia, mas o login na sua conta é manual: `sudo tailscale up`. Nenhuma chave de autenticação é gravada no repositório.
- Não adiciona ninguém ao grupo `docker`: ele equivale a conceder privilégios de root. Use `sudo docker` e `sudo docker compose`.
- iperf3 é instalado sem solicitar inicialização automática de daemon. Para um teste de rede, inicie explicitamente `iperf3 -s` e encerre depois.
- Não faz upgrade geral do sistema, não reinicia a máquina, não remove runtimes antigos nem dados, não executa `sensors-detect` e não configura testes SMART automáticos. A disponibilidade de sensores/SMART/áudio depende do hardware e das permissões.
- Se encontrar pacotes conflitantes com o Docker oficial (`docker.io`, `containerd`, `runc`, etc.), registra o conflito e continua os outros aplicativos. Remova-os apenas após verificar o que está em uso; o foco é fresh install.
- Em uma instalação normal criada por este script, pode executá-lo novamente: mantém configurações locais pelo `--force-confold`, atualiza pacotes conforme APT e cria logs novos. Não é um gerenciador genérico para servidores com repositórios Docker/Tailscale configurados de outras formas; entradas duplicadas antigas precisam de revisão manual.

## Opções

```text
--no-color             Desativa cores. Também respeita NO_COLOR e terminal sem cor.
--log-dir DIRETORIO    Define um diretório novo para os logs.
--skip-services        Apenas instala/verifica pacotes; pula gerenciamento de serviços.
--docker-smoke-test    Baixa/executa hello-world com limite de 180 segundos.
-h, --help             Exibe ajuda, sem precisar de sudo.
```

`--skip-services` é voltado aos testes em containers sem systemd. Não use no servidor se quiser que o script também habilite/verifique seus serviços. Instalações de pacotes ainda podem iniciar serviços pelos próprios scripts do APT; essa opção não bloqueia scripts de manutenção dos pacotes.

## Testes

```bash
bash -n install.sh
python3 -m unittest discover -s tests -v
shellcheck install.sh
```

O GitHub Actions roda os testes acima e uma instalação real dos pacotes em container limpo `ubuntu:24.04`, com `--skip-services`. Os logs ficam disponíveis como artifact. Esse teste de pacotes não equivale a testar serviços systemd, hardware ou autenticação Tailscale em uma máquina física. O Docker hello-world é opt-in para não depender do Docker Hub na instalação normal.

## Referências oficiais

- https://docs.docker.com/engine/install/ubuntu/
- https://pkgs.tailscale.com/stable/#ubuntu-noble
- https://documentation.ubuntu.com/server/how-to/security/firewalls/

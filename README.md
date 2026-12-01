# Instalador do bot de WhatsApp

Instalador público do bot de atendimento por WhatsApp (OpenWA, bot e painel em Docker). Este repositório guarda só o script de instalação e o número da última versão liberada. Não há segredos aqui: a instalação pede o serial de licença, e o acesso à imagem vem do servidor de licença.

Uso (Ubuntu 22.04+ ou Debian 12+, com acesso de administrador). Instala a última versão liberada, a do arquivo `versao.txt`:

```bash
curl -fsSL https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/install.sh | sudo bash
```

Para instalar uma versão escolhida:

```bash
curl -fsSL https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/install.sh | sudo bash -s -- --versao 0.3.3
```

Para atualizar uma instalação, informe sempre a versão:

```bash
curl -fsSL https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/install.sh | sudo bash -s -- --atualizar --versao X.Y.Z --pasta /opt/bot-<nome>
```

Estado: em teste. A imagem do bot é privada no GitHub Container Registry.

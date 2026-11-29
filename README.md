# Instalador do bot de WhatsApp

Instalador público do bot de atendimento por WhatsApp (OpenWA, bot e painel em Docker). Este repositório guarda só o script de instalação. Não há segredos aqui: a instalação pede o serial de licença, e o acesso à imagem vem do servidor de licença.

Uso (Ubuntu 24.04, com acesso de administrador):

```bash
curl -fsSL https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/install.sh | sudo bash -s -- --versao 0.3.1
```

Quem já instalou a `0.3.0` atualiza por aqui (a cópia local do instalador da `0.3.0` ainda pede o token):

```bash
curl -fsSL https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/install.sh | sudo bash -s -- --atualizar --versao 0.3.1 --pasta /opt/bot-<nome>
```

Estado: em teste. A versão do bot é a `0.3.1`, e a imagem é privada no GitHub Container Registry.

# Instalador do bot de WhatsApp

Instalador público do bot de atendimento por WhatsApp (OpenWA, bot e painel em Docker). Este repositório guarda só o script de instalação. Não há segredos aqui: o token de acesso à imagem é pedido durante a instalação.

Uso (Ubuntu 24.04, com acesso de administrador):

```bash
curl -fsSL https://raw.githubusercontent.com/vanderlpp/bot-whatsapp-instalador/main/install.sh | sudo bash -s -- --versao 0.2.2
```

Estado: em teste. A versão do bot é a `0.2.2`, e a imagem é privada no GitHub Container Registry.

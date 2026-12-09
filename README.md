# Loja DRC: versão com login próprio

Esta é a loja DRC pronta para funcionar num site próprio, com:

- **Criar conta e entrar com e-mail e senha**, com confirmação por e-mail
- **Entrar com Google**
- **Esqueci minha senha** (link por e-mail) e **trocar senha**
- **Minha conta**: pedidos, favoritos e dados de entrega
- **Painel administrativo** só para administradores, com a nova aba **Clientes e equipe**, onde o proprietário promove ou remove administradores
- Tudo o que já existia: catálogo, estoque por cor e tamanho, carrinho, pedidos, rastreio, avaliações verificadas, cupons, relatórios, aparência e configurações

O banco de dados e o login ficam no **Supabase** e o site fica na **Vercel**. Os dois têm plano gratuito para começar.

---

## O que tem nesta pasta

| Arquivo | Para que serve |
|---|---|
| `index.html` | A loja inteira |
| `config.js` | Onde você cola o endereço e a chave pública do Supabase |
| `js/supabase-adapter.js` | Liga a loja ao Supabase (banco, login, fotos) |
| `supabase/schema.sql` | Cria as tabelas, as regras de segurança e o espaço das fotos |
| `supabase/seed.sql` | Catálogo atual (13 produtos de demonstração), cores, tamanhos, coleções, cupons e configurações |
| `vercel.json` | Configuração de segurança para a Vercel |

---

## Passo 1: criar o projeto no Supabase (cerca de 5 minutos)

1. Acesse **supabase.com**, crie uma conta e clique em **New project**. Escolha a região **South America (São Paulo)** e anote a senha do banco.
2. Quando o projeto estiver pronto, abra **SQL Editor → New query**, cole todo o conteúdo de `supabase/schema.sql` e clique em **Run**.
3. Abra outra **New query**, cole o conteúdo de `supabase/seed.sql` e clique em **Run**.
4. Vá em **Project Settings → API** (ou no botão **Connect**) e copie:
   - **Project URL**, algo como `https://abcd1234.supabase.co`
   - **anon public key**, uma chave longa que começa com `eyJ...`
5. Abra o arquivo `config.js` e cole os dois valores nos lugares indicados.

> A chave **anon public** foi feita para ficar no site; quem protege os dados são as regras do banco.
> **Nunca** coloque a chave `service_role` no site.

---

## Passo 2: publicar na Vercel (cerca de 5 minutos)

O caminho mais simples, sem usar terminal:

1. Crie uma conta no **github.com** e um repositório novo, por exemplo `loja-drc`, que pode ser privado.
2. No repositório, clique em **Add file → Upload files** e arraste **todos os arquivos e pastas** desta pasta. Já com o `config.js` preenchido.
3. Crie uma conta na **vercel.com** usando a mesma conta do GitHub.
4. Clique em **Add New → Project**, escolha o repositório `loja-drc` e clique em **Deploy**. Não precisa mudar nenhuma opção.
5. A Vercel mostra o endereço da loja, por exemplo `https://loja-drc.vercel.app`.

Domínio próprio, como `drc.com.br`: na Vercel, **Project → Settings → Domains**, depois siga as instruções para apontar o domínio.

> Alternativa com terminal: com o Node instalado, rode `npx vercel` dentro desta pasta.

---

## Passo 3: ligar o login ao endereço da loja

No Supabase, abra **Authentication → URL Configuration**:

- **Site URL:** o endereço da loja, por exemplo `https://loja-drc.vercel.app`
- **Redirect URLs:** adicione `https://loja-drc.vercel.app/**`, e também o seu domínio próprio se tiver um

Sem isso, os links de confirmação de e-mail e o login com Google voltam para o lugar errado.

---

## Passo 4: tornar-se o proprietário da loja

1. Abra a loja publicada, clique no ícone de pessoa e em **Criar conta**. Confirme o e-mail pelo link que chegar.
2. No Supabase, em **SQL Editor**, rode trocando pelo seu e-mail:
   ```sql
   update public.profiles set role = 'owner' where email = 'seu@email.com';
   ```
3. Recarregue a loja. Em **Minha conta** aparece **Proprietário** e o botão **Abrir o painel**.

Para dar acesso de administrador a outra pessoa: ela cria a conta na loja e você, no painel, vai em **Clientes e equipe** e muda o papel dela para **Administrador**.

---

## Passo 5 (opcional): entrar com Google

1. Acesse **console.cloud.google.com**, crie um projeto e configure a **OAuth consent screen**: tipo *External*, nome da loja e e-mail de suporte.
2. Em **Credentials → Create credentials → OAuth client ID**, escolha *Web application*.
3. Em **Authorized redirect URIs**, cole o endereço que o Supabase mostra em **Authentication → Providers → Google → Callback URL**. É parecido com `https://abcd1234.supabase.co/auth/v1/callback`.
4. Copie o **Client ID** e o **Client Secret** para **Supabase → Authentication → Providers → Google** e ative.

Enquanto isso não for feito, o botão "Continuar com Google" mostra a mensagem *"O login com Google ainda não foi ativado pela loja"*. O login por e-mail funciona normalmente.

---

## Passo 6 (recomendado antes de vender): e-mails da loja

O Supabase envia os e-mails de confirmação e de recuperação de senha, mas o envio padrão tem limite baixo por hora e sai com remetente genérico. Para a loja em produção:

- **Authentication → Emails → SMTP Settings:** conecte um serviço de e-mail, como Resend, Brevo ou Amazon SES, com o domínio da DRC.
- **Authentication → Email Templates:** traduza e personalize as mensagens com o nome DRC.

---

## Como a segurança funciona

As regras ficam no banco, então valem mesmo que alguém mexa no código do navegador:

- Qualquer visitante vê o catálogo, as configurações públicas e as avaliações.
- Cada cliente só vê e altera os próprios pedidos, carrinho, favoritos e dados de entrega.
- O cliente só consegue **criar** pedidos como "aguardando pagamento". Não consegue mudar status, valores ou rastreio de um pedido existente.
- Avaliações só são aceitas de quem tem **pedido entregue** com aquele produto.
- Produtos, preços, estoque, cupons, fotos e configurações só podem ser alterados por administradores.
- Ninguém se promove a administrador; só o proprietário muda papéis.
- Os dados de entrega salvos em "Minha conta" são privados: nem os administradores os leem fora dos pedidos.

Essas regras foram testadas num banco Postgres local, com os mesmos papéis do Supabase: visitante, cliente, outro cliente e proprietário.

---

## O que continua pendente

- **Pagamento automático (Mercado Pago):** precisa de uma função no servidor (Supabase Edge Function) com o *access token* e o *webhook* do Mercado Pago. Até lá, o pedido fica "aguardando pagamento" e você confirma no painel depois de conferir o pagamento.
- **Valor do pedido:** o total é calculado no navegador. Ao confirmar um pagamento, confira se o valor recebido bate com o pedido. A função de pagamento citada acima resolve isso de forma definitiva.
- **Frete em tempo real** (Melhor Envio, Correios): também precisa de função no servidor. Hoje vale a tabela de frete da loja.
- **E-mails automáticos de pedido** (confirmação, envio): precisam de um serviço de e-mail conectado.
- **Fotos:** as que você enviar na versão do Claude não são copiadas. Envie de novo pelo painel desta versão; elas ficam no Supabase Storage.

---

## Testar no computador antes de publicar (opcional)

Com o Python instalado, dentro desta pasta:
```
python -m http.server 8000
```
Depois abra `http://localhost:8000`. Para o login funcionar localmente, adicione `http://localhost:8000/**` em **Redirect URLs** no Supabase.

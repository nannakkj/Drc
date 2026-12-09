

## Formas de entrar: Google, e-mail e celular na mesma conta

Cada conta pode ter uma, duas ou as três formas de entrar. Em **Minha conta → Formas de entrar** o cliente conecta ou desconecta cada uma. A última forma que sobrar não pode ser desconectada.

- Se a pessoa entra com um Google que tem o **mesmo e-mail** de uma conta já confirmada, o Supabase junta tudo na mesma conta automaticamente.
- Para ligar um Google com **outro e-mail**, ative em Supabase → Authentication → Sign In / Providers a opção **Allow manual linking**.
- O banco precisa do arquivo `supabase/update-login.sql` (rode uma vez no SQL Editor).

### Ativar o Google
1. Em console.cloud.google.com, crie um projeto, configure a tela de consentimento OAuth (tipo "Externo") e crie uma credencial **ID do cliente OAuth** do tipo "Aplicativo da Web".
2. Em "URIs de redirecionamento autorizados", coloque `https://SEU-PROJETO.supabase.co/auth/v1/callback`.
3. Copie o Client ID e o Client Secret para Supabase → Authentication → Sign In / Providers → Google e ative.

### Ativar o celular (SMS)
O envio de SMS é cobrado pelo provedor (Twilio, MessageBird, Vonage ou TextLocal). Crie a conta no provedor, depois em Supabase → Authentication → Sign In / Providers → Phone ative o provedor e cole as credenciais dele. Sem isso o site mostra "O login por celular ainda não foi ativado pela loja".

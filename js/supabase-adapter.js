/* =====================================================================
   DRC · ponte entre a loja e o Supabase
   A loja foi escrita sobre três serviços: "db" (documentos em tempo real),
   "user" (quem está logado) e "assets" (fotos). Este arquivo entrega esses
   mesmos três serviços usando o Supabase, e acrescenta o login (window.DRC_AUTH).
   ===================================================================== */
import { createClient } from 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.119.2/+esm';

const CFG = window.DRC_CONFIG || {};
const configured = /^https:\/\//.test(CFG.SUPABASE_URL || '') && (CFG.SUPABASE_ANON_KEY || '').length > 20;

function fail(name) { window.__sbResolve(async () => null); console.error('DRC: ' + name); }

if (!configured) {
  window.DRC_AUTH = { ready: false, reason: 'config' };
  fail('preencha SUPABASE_URL e SUPABASE_ANON_KEY em config.js');
} else {
  const sb = createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, flowType: 'pkce' }
  });
  window.__sb = sb;

  /* ---------------- sessão e perfil ---------------- */
  const { data: { session } } = await sb.auth.getSession();
  const authUser = session?.user || null;
  let profile = null;
  if (authUser) {
    const { data } = await sb.from('profiles').select('name,email,role').eq('id', authUser.id).maybeSingle();
    profile = data || { name: authUser.user_metadata?.full_name || authUser.email, email: authUser.email, role: 'cliente' };
  }
  const role = profile?.role || null;

  /* ---------------- erros no formato que a loja espera ---------------- */
  const mapErr = (e) => {
    const m = e?.message || String(e);
    const code = /row-level security|permission denied|violates|Pedido|Pedidos|avaliar|moderada|Campo|papéis|Formato/i.test(m) ? 'invalid_argument'
      : /fetch|network|Failed/i.test(m) ? 'unavailable' : 'invalid_argument';
    return { code, message: m };
  };

  /* ---------------- banco de documentos ---------------- */
  const listeners = new Set(); // atualiza a tela logo após as próprias gravações
  const notifyLocal = (path) => { const col = path.replace(/\/[^/]+$/, ''); listeners.forEach((l) => { if (l.key === path || l.key === col) l.reload(); }); };
  const snapDoc = (path, row) => ({
    id: path.split('/').pop(), exists: !!row,
    data: () => (row ? row.data : undefined),
    metadata: { fromCache: false, hasPendingWrites: false }
  });
  const isObj = (v) => v && typeof v === 'object' && !Array.isArray(v);
  const merge = (a, b) => { const o = { ...a }; for (const k in b) o[k] = isObj(a?.[k]) && isObj(b[k]) ? merge(a[k], b[k]) : b[k]; return o; };
  let chn = 0;
  const watch = (key, filter, load, next, error) => {
    let alive = true;
    const run = async () => { try { const s = await load(); if (alive) next(s); } catch (e) { if (alive && error) error(mapErr(e)); } };
    const entry = { key, reload: run };
    listeners.add(entry);
    run();
    const ch = sb.channel('drc-' + (++chn))
      .on('postgres_changes', { event: '*', schema: 'public', table: 'docs', filter }, () => run())
      .subscribe();
    return () => { alive = false; listeners.delete(entry); sb.removeChannel(ch); };
  };

  function doc(path) {
    const ref = {
      id: path.split('/').pop(), path,
      async get() {
        const { data, error } = await sb.from('docs').select('path,data').eq('path', path).maybeSingle();
        if (error) throw mapErr(error);
        return snapDoc(path, data);
      },
      async set(d) {
        const { error } = await sb.from('docs').upsert({ path, data: d }, { onConflict: 'path' });
        if (error) throw mapErr(error);
        notifyLocal(path);
      },
      async update(d) {
        const s = await ref.get();
        if (!s.exists) throw { code: 'invalid_argument', message: 'documento não existe' };
        return ref.set(merge(s.data(), d));
      },
      async delete() {
        const { error } = await sb.from('docs').delete().eq('path', path);
        if (error) throw mapErr(error);
        notifyLocal(path);
      },
      onSnapshot(next, error) { return watch(path, `path=eq.${path}`, ref.get, next, error); },
      collection(c) { return coll(path + '/' + c); }
    };
    return ref;
  }
  function coll(c) {
    const ref = {
      path: c,
      doc(id) { return doc(c + '/' + (id || crypto.randomUUID())); },
      async add(d) { const r = ref.doc(); await r.set(d); return r; },
      async get() {
        const { data, error } = await sb.from('docs').select('path,data').eq('col', c).order('path').limit(1000);
        if (error) throw mapErr(error);
        const docs = (data || []).map((r) => snapDoc(r.path, r));
        return { docs, size: docs.length, empty: !docs.length, metadata: { fromCache: false, hasPendingWrites: false }, docChanges: () => [] };
      },
      onSnapshot(next, error) { return watch(c, `col=eq.${c}`, ref.get, next, error); }
    };
    return ref;
  }
  const db = { doc, collection: coll };

  /* ---------------- usuário ---------------- */
  const nameCache = {};
  const user = {
    async id() { return authUser ? authUser.id : null; },
    async canEdit() { return role === 'admin' || role === 'owner'; },
    async isOwner() { return role === 'owner'; },
    async can() { return null; },
    async me() { return authUser ? { name: profile?.name || '', email: authUser.email } : null; },
    async profiles(ids) {
      const need = ids.filter((i) => !(i in nameCache) && /^[0-9a-f-]{36}$/i.test(i));
      if (need.length) {
        const { data } = await sb.rpc('public_names', { ids: need });
        need.forEach((i) => (nameCache[i] = ''));
        (data || []).forEach((r) => (nameCache[r.id] = r.name || ''));
      }
      return Object.fromEntries(ids.map((i) => [i, { name: nameCache[i] || '' }]));
    }
  };

  /* ---------------- fotos (Storage, bucket "fotos") ---------------- */
  const BUCKET = 'fotos';
  window.__imgUrl = (id) => sb.storage.from(BUCKET).getPublicUrl(id).data.publicUrl;
  const assets = {
    async upload(blob) {
      const ext = (blob.type || 'image/jpeg').split('/')[1].replace('jpeg', 'jpg');
      const id = `produtos/${new Date().toISOString().slice(0, 10)}/${crypto.randomUUID()}.${ext}`;
      const { error } = await sb.storage.from(BUCKET).upload(id, blob, { contentType: blob.type || 'image/jpeg', cacheControl: '31536000' });
      if (error) throw mapErr(error);
      return { id, url: window.__imgUrl(id), sizeBytes: blob.size, contentType: blob.type };
    },
    async delete(id) { await sb.storage.from(BUCKET).remove([id]); },
    async list() { return { assets: [], usage: null }; }
  };

  /* ---------------- login ---------------- */
  const back = () => location.origin + location.pathname;
  const ptErr = (e) => {
    const m = e?.message || e?.error_description || String(e || '');
    console.error('DRC login:', e);
    if (/Invalid login credentials/i.test(m)) return 'E-mail ou senha incorretos.';
    if (/Email not confirmed/i.test(m)) return 'Confirme seu e-mail pelo link que enviamos antes de entrar.';
    if (/already registered|already been registered|already exists/i.test(m)) return 'Já existe uma conta com este e-mail. Entre ou recupere a senha.';
    if (/not authorized|not allowed to send/i.test(m)) return 'O Supabase ainda não pode enviar e-mail para este endereço. Configure um SMTP próprio (Passo 6 do README) ou, para testar, desative "Confirm email" no Supabase.';
    if (/sending (confirmation|recovery|magic|invite)|send.*e-?mail|smtp/i.test(m)) return 'O Supabase não conseguiu enviar o e-mail de confirmação. Configure o SMTP (Passo 6 do README) ou, para testar, desative "Confirm email".';
    if (/rate limit|too many|over_email_send_rate_limit/i.test(m)) return 'Limite de envio de e-mails do Supabase atingido. Aguarde uma hora ou configure um SMTP próprio.';
    if (/Invalid API key|No API key|apikey|Invalid JWT|JWT/i.test(m)) return 'A chave do Supabase no config.js está incorreta. Copie de novo a chave pública (anon ou publishable).';
    if (/Database error/i.test(m)) return 'Erro no banco ao criar a conta. Rode de novo o arquivo supabase/schema.sql no SQL Editor.';
    if (/Signups? not allowed|signup.*disabled/i.test(m)) return 'O cadastro está desativado no Supabase: ative "Allow new users to sign up".';
    if (/Password should be at least/i.test(m)) return 'A senha é curta demais para a regra configurada no Supabase.';
    if (/Password should contain|weak|pwned|leaked/i.test(m)) return 'Senha fraca para a regra do Supabase: use letras maiúsculas, minúsculas, números e símbolos.';
    if (/invalid.*email|email.*invalid|validate email/i.test(m)) return 'Este e-mail não foi aceito. Confira se está digitado corretamente.';
    if (/phone.*(provider|disabled|not enabled)|sms.*(provider|disabled)|Unsupported phone|Phone signups are disabled/i.test(m)) return 'O login por celular ainda não foi ativado pela loja (falta configurar o envio de SMS no Supabase).';
    if (/provider is not enabled|Unsupported provider/i.test(m)) return 'O login com Google ainda não foi ativado pela loja.';
    if (/manual linking/i.test(m)) return 'A loja ainda não ativou a ligação de contas (opção "Allow manual linking" no Supabase).';
    if (/identity.*already.*(linked|exists)|already linked/i.test(m)) return 'Essa conta Google já está ligada a outra conta da loja.';
    if (/(phone|number).*(already|registered|exists)/i.test(m)) return 'Esse celular já está ligado a outra conta.';
    if (/at least (1|one|2) identit|single identity|only identity/i.test(m)) return 'Essa é a única forma de entrar na sua conta. Adicione outra antes de desconectar esta.';
    if (/token.*(expired|invalid)|otp.*(expired|invalid)|invalid.*(otp|code)/i.test(m)) return 'Código incorreto ou vencido. Peça um novo código.';
    if (/invalid.*phone|phone.*invalid/i.test(m)) return 'Número de celular inválido. Use DDD + número.';
    if (/Failed to fetch|NetworkError|Load failed|fetch/i.test(m)) return 'Sem conexão com o Supabase. Confira o SUPABASE_URL no config.js.';
    return 'Não foi possível concluir. Detalhe do Supabase: ' + (m || 'erro desconhecido');
  };
  window.DRC_AUTH = {
    ready: true,
    user: authUser ? { id: authUser.id, email: authUser.email || '', phone: authUser.phone || '', name: profile?.name || '', provider: authUser.app_metadata?.provider || 'email', providers: [...new Set((authUser.identities || []).map(i => i.provider))] } : null,
    role,
    async signIn(email, password) { const { error } = await sb.auth.signInWithPassword({ email, password }); return error ? ptErr(error) : null; },
    async signUp(name, email, password) {
      const { data, error } = await sb.auth.signUp({ email, password, options: { data: { full_name: name }, emailRedirectTo: back() } });
      if (error) return { error: ptErr(error) };
      return { confirm: !data.session };
    },
    async google() { const { error } = await sb.auth.signInWithOAuth({ provider: 'google', options: { redirectTo: back() } }); return error ? ptErr(error) : null; },
    async reset(email) { const { error } = await sb.auth.resetPasswordForEmail(email, { redirectTo: back() + '#nova-senha' }); return error ? ptErr(error) : null; },
    async newPassword(password) { const { error } = await sb.auth.updateUser({ password }); return error ? ptErr(error) : null; },
    async updateName(name) { if (!authUser) return 'Entre primeiro.'; const { error } = await sb.from('profiles').update({ name }).eq('id', authUser.id); return error ? ptErr(error) : null; },
    /* celular: código por SMS (cria a conta na primeira vez) */
    async phoneSend(phone, name) { const { error } = await sb.auth.signInWithOtp({ phone, options: { channel: 'sms', data: name ? { full_name: name } : undefined } }); return error ? ptErr(error) : null; },
    async phoneVerify(phone, token) { const { error } = await sb.auth.verifyOtp({ phone, token, type: 'sms' }); return error ? ptErr(error) : null; },
    /* formas de entrar na conta logada */
    async linkGoogle() { sessionStorage.setItem('drc.goto', 'conta'); const { error } = await sb.auth.linkIdentity({ provider: 'google', options: { redirectTo: back() } }); if (error) sessionStorage.removeItem('drc.goto'); return error ? ptErr(error) : null; },
    async unlink(provider) {
      const { data, error } = await sb.auth.getUserIdentities();
      if (error) return ptErr(error);
      const list = data?.identities || [];
      if (list.length < 2) return 'Essa é a única forma de entrar na sua conta. Adicione outra antes de desconectar esta.';
      const idt = list.find(i => i.provider === provider);
      if (!idt) return null;
      const r = await sb.auth.unlinkIdentity(idt);
      if (r.error) return ptErr(r.error);
      await sb.auth.refreshSession(); return null;
    },
    async addPhone(phone) { const { error } = await sb.auth.updateUser({ phone }); return error ? ptErr(error) : null; },
    async verifyPhoneChange(phone, token) { const { error } = await sb.auth.verifyOtp({ phone, token, type: 'phone_change' }); if (!error) await sb.auth.refreshSession(); return error ? ptErr(error) : null; },
    async addEmailPassword(email, password) {
      const attrs = { password }; if (email && email !== authUser?.email) attrs.email = email;
      const { error } = await sb.auth.updateUser(attrs, { emailRedirectTo: back() });
      if (error) return { error: ptErr(error) };
      await sb.auth.refreshSession(); return { confirm: !!attrs.email };
    },
    async signOut() { await sb.auth.signOut(); location.hash = 'inicio'; location.reload(); }
  };

  /* Ao entrar, sair ou voltar do Google, recarrega para a loja montar a sessão nova */
  const startUser = authUser?.id || null;
  sb.auth.onAuthStateChange((event, s) => {
    if (event === 'PASSWORD_RECOVERY') { location.hash = 'nova-senha'; return; }
    const now = s?.user?.id || null;
    if ((event === 'SIGNED_IN' || event === 'SIGNED_OUT') && now !== startUser) {
      const after = sessionStorage.getItem('drc.after');
      sessionStorage.removeItem('drc.after');
      if (after && now) location.hash = after;
      location.reload();
    }
  });

  /* volta para "Minha conta" depois de ligar o Google */
  const goto = sessionStorage.getItem('drc.goto');
  if (goto && authUser) { sessionStorage.removeItem('drc.goto'); location.hash = goto; }

  const services = { db, user, assets: role === 'admin' || role === 'owner' ? assets : null };
  window.__sbResolve(async (name) => services[name] ?? null);
}

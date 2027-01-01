-- OBG Audit · base de datos en la nube (PostgreSQL / Supabase)
-- © Oscar Betanzos D' Gyves. Todos los derechos reservados.
--
-- Las tablas viven en el esquema "obg", que la API no expone. La app solo puede
-- usar las funciones public.obg_*, y cada una revisa quién llama y qué puesto tiene.
-- Se puede ejecutar varias veces sin perder datos.

create schema if not exists obg;
revoke all on schema obg from public;

create table if not exists obg.negocios (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  moneda text not null default 'MXN',
  ticket text not null default '',
  rev bigint not null default 0,
  folio bigint not null default 0,
  creado_por uuid references auth.users(id) on delete set null,
  creado timestamptz not null default now()
);
create table if not exists obg.miembros (
  negocio uuid not null references obg.negocios(id) on delete cascade,
  usuario uuid not null references auth.users(id) on delete cascade,
  nombre text not null default '',
  rol text not null check (rol in ('dueno','encargado','vendedor')),
  desde timestamptz not null default now(),
  primary key (negocio, usuario)
);
create index if not exists miembros_usuario on obg.miembros(usuario);
create table if not exists obg.invitaciones (
  codigo text primary key,
  negocio uuid not null references obg.negocios(id) on delete cascade,
  rol text not null check (rol in ('dueno','encargado','vendedor')),
  vence timestamptz not null default now() + interval '7 days'
);
create index if not exists invitaciones_negocio on obg.invitaciones(negocio);
create table if not exists obg.articulos (
  negocio uuid not null references obg.negocios(id) on delete cascade,
  id text not null,
  data jsonb not null,
  rev bigint not null,
  borrado boolean not null default false,
  primary key (negocio, id)
);
create index if not exists articulos_rev on obg.articulos(negocio, rev);
create table if not exists obg.movimientos (
  negocio uuid not null references obg.negocios(id) on delete cascade,
  tipo text not null check (tipo in ('compras','produccion','ventas','perdidas','gastos','ajustes')),
  id text not null,
  data jsonb not null,
  usuario uuid references auth.users(id) on delete set null,
  rev bigint not null,
  borrado boolean not null default false,
  primary key (negocio, tipo, id)
);
create index if not exists movimientos_rev on obg.movimientos(negocio, rev);

alter table obg.negocios enable row level security;
alter table obg.miembros enable row level security;
alter table obg.invitaciones enable row level security;
alter table obg.articulos enable row level security;
alter table obg.movimientos enable row level security;

-- ---------- Ayudas internas ----------
create or replace function obg.n(d jsonb, k text) returns numeric language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(d->k) = 'number' and abs((d->>k)::numeric) < 1e12 then round((d->>k)::numeric, 6) end $$;
create or replace function obg.t(d jsonb, k text, maximo int) returns text language sql immutable set search_path = '' as $$
  select left(btrim(coalesce(d->>k, '')), maximo) $$;
create or replace function obg.falla(m text) returns void language plpgsql set search_path = '' as $$
begin raise exception '%', m using errcode = 'P0001'; end $$;
create or replace function obg.fecha(d jsonb) returns text language plpgsql stable set search_path = '' as $$
declare f text := d->>'fecha'; x date;
begin
  if f is null or f !~ '^\d{4}-\d{2}-\d{2}$' then perform obg.falla('Escribe una fecha válida.'); end if;
  begin x := f::date; exception when others then perform obg.falla('Escribe una fecha válida.'); end;
  if x > (now() at time zone 'utc' + interval '14 hours')::date then perform obg.falla('La fecha no puede ser posterior a hoy.'); end if;
  return f;
end $$;
create or replace function obg.idmov(d jsonb) returns text language plpgsql immutable set search_path = '' as $$
begin
  if coalesce(d->>'id','') !~ '^[A-Za-z0-9_-]{4,60}$' then perform obg.falla('El registro no tiene una clave válida.'); end if;
  return d->>'id';
end $$;
create or replace function obg.num(x numeric) returns text language sql immutable set search_path = '' as $$
  select trim_scale(round(x, 2))::text $$;

create or replace function obg.articulo(p_neg uuid, p_id text) returns jsonb language sql stable set search_path = '' as $$
  select data from obg.articulos where negocio = p_neg and id = p_id and not borrado $$;
create or replace function obg.pon_articulo(p_neg uuid, p_id text, p_data jsonb, p_rev bigint) returns void language sql set search_path = '' as $$
  insert into obg.articulos(negocio, id, data, rev) values (p_neg, p_id, p_data, p_rev)
  on conflict (negocio, id) do update set data = excluded.data, rev = excluded.rev, borrado = false $$;
create or replace function obg.pon_mov(p_neg uuid, p_tipo text, p_data jsonb, p_rev bigint) returns void language plpgsql set search_path = '' as $$
declare quien text;
begin
  select nombre into quien from obg.miembros where negocio = p_neg and usuario = auth.uid();
  insert into obg.movimientos(negocio, tipo, id, data, usuario, rev) values (p_neg, p_tipo, p_data->>'id',
    p_data || jsonb_build_object('por', coalesce(quien, ''), 'ts', floor(extract(epoch from clock_timestamp()) * 1000)), auth.uid(), p_rev);
end $$;
-- Entra existencia: costo promedio ponderado
create or replace function obg.entra(p_neg uuid, p_id text, q numeric, cu numeric, p_rev bigint) returns void language plpgsql set search_path = '' as $$
declare a jsonb := obg.articulo(p_neg, p_id); s numeric; c numeric; tot numeric;
begin
  if a is null then return; end if;
  s := coalesce(obg.n(a,'stock'),0); c := coalesce(obg.n(a,'costo'),0); tot := s + q;
  c := case when tot > 1e-9 then round((s*c + q*cu)/tot, 6) else cu end;
  perform obg.pon_articulo(p_neg, p_id, a || jsonb_build_object('stock', round(tot,6), 'costo', c), p_rev);
end $$;
-- Se revierte una entrada
create or replace function obg.revierte(p_neg uuid, p_id text, q numeric, cu numeric, p_rev bigint) returns void language plpgsql set search_path = '' as $$
declare a jsonb := obg.articulo(p_neg, p_id); s numeric; c numeric; resto numeric; c2 numeric;
begin
  if a is null then return; end if;
  s := coalesce(obg.n(a,'stock'),0); c := coalesce(obg.n(a,'costo'),0); resto := s - q;
  if resto > 1e-9 then c2 := (s*c - q*cu)/resto; if c2 >= 0 then c := round(c2,6); end if; end if;
  perform obg.pon_articulo(p_neg, p_id, a || jsonb_build_object('stock', round(greatest(0,resto),6), 'costo', c), p_rev);
end $$;
-- Sale existencia (venta, pérdida o consumo). Devuelve el costo del momento
create or replace function obg.sale(p_neg uuid, p_id text, q numeric, p_rev bigint) returns numeric language plpgsql set search_path = '' as $$
declare a jsonb := obg.articulo(p_neg, p_id); s numeric;
begin
  if a is null then perform obg.falla('Elige un artículo.'); end if;
  s := coalesce(obg.n(a,'stock'),0);
  if s + 1e-9 < q then perform obg.falla(format('Solo hay %s %s de %s en existencia.', obg.num(s), a->>'unidad', a->>'nombre')); end if;
  perform obg.pon_articulo(p_neg, p_id, a || jsonb_build_object('stock', round(s - q,6)), p_rev);
  return coalesce(obg.n(a,'costo'),0);
end $$;
create or replace function obg.rol(p_neg uuid) returns text language plpgsql stable set search_path = '' as $$
declare r text;
begin
  select rol into r from obg.miembros where negocio = p_neg and usuario = auth.uid();
  if r is null then raise exception 'Ya no tienes acceso a este negocio.' using errcode = '42501'; end if;
  return r;
end $$;

-- ---------- Lectura: solo lo que cada puesto puede ver, y solo lo que cambió ----------
create or replace function public.obg_estado(p_negocio uuid, p_desde bigint default 0) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r text := obg.rol(p_negocio); g obg.negocios; res jsonb; k text; filas jsonb; idos jsonb; borr jsonb := '{}';
begin
  select * into g from obg.negocios where id = p_negocio;
  res := jsonb_build_object('rev', g.rev, 'rol', r, 'nombre', g.nombre, 'moneda', g.moneda, 'ticket', g.ticket);
  if g.rev = p_desde then return res || '{"igual":true}'; end if;
  select coalesce(jsonb_agg(case when r = 'vendedor' then data - 'costo' - 'receta' - 'manoObraUnit' - 'minimo' else data end)
           filter (where not borrado and (r <> 'vendedor' or data->>'tipo' <> 'materia')), '[]'),
         coalesce(jsonb_agg(id) filter (where borrado or (r = 'vendedor' and data->>'tipo' = 'materia')), '[]')
    into filas, idos from obg.articulos where negocio = p_negocio and rev > p_desde;
  res := res || jsonb_build_object('productos', filas); borr := borr || jsonb_build_object('productos', idos);
  foreach k in array array['compras','produccion','ventas','perdidas','gastos','ajustes'] loop
    if r = 'vendedor' and k <> 'ventas' or r = 'encargado' and k = 'gastos' then continue; end if;
    select coalesce(jsonb_agg(case when r <> 'dueno' and k = 'ventas' then data - 'costoUnit' else data end) filter (where not borrado), '[]'),
           coalesce(jsonb_agg(id) filter (where borrado), '[]')
      into filas, idos from obg.movimientos
      where negocio = p_negocio and tipo = k and rev > p_desde and (r <> 'vendedor' or usuario = auth.uid());
    res := res || jsonb_build_object(k, filas); borr := borr || jsonb_build_object(k, idos);
  end loop;
  return res || jsonb_build_object('borrados', borr);
end $$;

-- ---------- Escritura: todo cambio pasa por aquí ----------
create or replace function public.obg_accion(p_negocio uuid, p_accion text, p_datos jsonb, p_desde bigint default 0) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r text := obg.rol(p_negocio); v bigint; fo bigint; a jsonb; x jsonb; i jsonb; d jsonb := p_datos;
  q numeric; cu numeric; c numeric; ci numeric; mo numeric; dif numeric; k text; mid text; f text; ins jsonb; rec jsonb; pid text; m text;
begin
  if not (p_accion = 'ventas' or r = 'dueno' or (r = 'encargado' and p_accion in ('compras','produccion','perdidas','articulo','cobrar'))) then
    raise exception 'Tu puesto no tiene permiso para hacer esto.' using errcode = '42501';
  end if;
  -- El candado evita que dos personas vendan la misma pieza al mismo tiempo
  update obg.negocios set rev = rev + 1 where id = p_negocio returning rev, folio into v, fo;

  if p_accion in ('compras','produccion','perdidas','gastos') then
    mid := obg.idmov(d);
    -- Si se cortó internet y la app reintenta, no se registra dos veces
    if exists (select 1 from obg.movimientos where negocio = p_negocio and tipo = p_accion and id = mid) then return public.obg_estado(p_negocio, p_desde); end if;
    f := obg.fecha(d); pid := d->>'productoId'; q := obg.n(d,'cantidad');
  end if;

  if p_accion = 'compras' then
    cu := obg.n(d,'costoUnit');
    if obg.articulo(p_negocio, pid) is null then perform obg.falla('Elige un artículo.'); end if;
    if q is null or q <= 0 then perform obg.falla('La cantidad debe ser mayor a cero.'); end if;
    if cu is null or cu < 0 then perform obg.falla('Escribe el costo unitario.'); end if;
    perform obg.entra(p_negocio, pid, q, cu, v);
    perform obg.pon_mov(p_negocio, 'compras', jsonb_build_object('id',mid,'fecha',f,'productoId',pid,'cantidad',q,'costoUnit',cu,'proveedor',obg.t(d,'proveedor',60)), v);

  elsif p_accion = 'perdidas' then
    if obg.articulo(p_negocio, pid) is null then perform obg.falla('Elige el artículo perdido.'); end if;
    if q is null or q <= 0 then perform obg.falla('La cantidad debe ser mayor a cero.'); end if;
    cu := obg.sale(p_negocio, pid, q, v);
    perform obg.pon_mov(p_negocio, 'perdidas', jsonb_build_object('id',mid,'fecha',f,'productoId',pid,'cantidad',q,'costoUnit',cu,'motivo',obg.t(d,'motivo',40),'nota',obg.t(d,'nota',120)), v);

  elsif p_accion = 'gastos' then
    c := obg.n(d,'monto');
    if obg.t(d,'concepto',80) = '' then perform obg.falla('Escribe el concepto del gasto.'); end if;
    if c is null or c <= 0 then perform obg.falla('El monto debe ser mayor a cero.'); end if;
    perform obg.pon_mov(p_negocio, 'gastos', jsonb_build_object('id',mid,'fecha',f,'concepto',obg.t(d,'concepto',80),'categoria',obg.t(d,'categoria',40),'monto',c), v);

  elsif p_accion = 'produccion' then
    a := obg.articulo(p_negocio, pid);
    if a is null then perform obg.falla('Elige el producto que fabricaste.'); end if;
    if q is null or q <= 0 then perform obg.falla('La cantidad producida debe ser mayor a cero.'); end if;
    mo := coalesce(obg.n(d,'manoObra'),0);
    if mo < 0 then perform obg.falla('La mano de obra no puede ser negativa.'); end if;
    ins := '[]'; rec := '[]'; ci := 0;
    for i in select jsonb_build_object('productoId', e->>'productoId', 'cantidad', sum(obg.n(e,'cantidad')))
             from jsonb_array_elements(case when jsonb_typeof(d->'insumos') = 'array' then d->'insumos' else '[]' end) e
             where obg.n(e,'cantidad') > 0 group by e->>'productoId' loop
      if i->>'productoId' = pid then perform obg.falla('Un producto no puede ser insumo de sí mismo.'); end if;
      x := obg.articulo(p_negocio, i->>'productoId');
      if x is null then perform obg.falla('Hay un insumo que ya no existe.'); end if;
      c := obg.n(i,'cantidad');
      if coalesce(obg.n(x,'stock'),0) + 1e-9 < c then
        perform obg.falla(format('No alcanza %s: tienes %s %s y necesitas %s.', x->>'nombre', obg.num(coalesce(obg.n(x,'stock'),0)), x->>'unidad', obg.num(c)));
      end if;
      cu := obg.sale(p_negocio, i->>'productoId', c, v);
      ins := ins || jsonb_build_array(i || jsonb_build_object('costoUnit', cu));
      rec := rec || jsonb_build_array(jsonb_build_object('productoId', i->>'productoId', 'cantidad', round(c/q,6)));
      ci := ci + c * cu;
    end loop;
    ci := round(ci,6); cu := round((ci + mo)/q,6);
    perform obg.entra(p_negocio, pid, q, cu, v);
    perform obg.pon_articulo(p_negocio, pid, obg.articulo(p_negocio, pid) || jsonb_build_object('receta', rec, 'manoObraUnit', round(mo/q,6)), v);
    perform obg.pon_mov(p_negocio, 'produccion', jsonb_build_object('id',mid,'fecha',f,'productoId',pid,'cantidad',q,'manoObra',mo,'insumos',ins,'costoInsumos',ci,'costoTotal',ci+mo,'costoUnit',cu), v);

  elsif p_accion = 'ventas' then
    f := obg.fecha(d);
    if jsonb_typeof(d->'lineas') is distinct from 'array' or jsonb_array_length(d->'lineas') = 0 then perform obg.falla('Agrega al menos un producto.'); end if;
    if jsonb_array_length(d->'lineas') > 200 then perform obg.falla('Son demasiados productos para una sola venta.'); end if;
    if exists (select 1 from obg.movimientos where negocio = p_negocio and tipo = 'ventas' and id = obg.idmov(d->'lineas'->0)) then return public.obg_estado(p_negocio, p_desde); end if;
    m := obg.t(d,'metodo',20);
    if m not in ('Efectivo','Tarjeta','Transferencia','Crédito') then perform obg.falla('Elige el método de pago.'); end if;
    if m = 'Crédito' and obg.t(d,'cliente',60) = '' then perform obg.falla('Para vender a crédito escribe el nombre del cliente.'); end if;
    fo := fo + 1; update obg.negocios set folio = fo where id = p_negocio;
    for i in select e from jsonb_array_elements(d->'lineas') e loop
      mid := obg.idmov(i); pid := i->>'productoId'; q := obg.n(i,'cantidad'); c := obg.n(i,'precio');
      a := obg.articulo(p_negocio, pid);
      if a is null or a->>'tipo' = 'materia' then perform obg.falla('Elige el producto vendido.'); end if;
      if q is null or q <= 0 then perform obg.falla('La cantidad debe ser mayor a cero.'); end if;
      -- El vendedor cobra siempre el precio del catálogo
      if r = 'vendedor' and coalesce(obg.n(a,'precio'),0) > 0 then c := obg.n(a,'precio'); end if;
      if c is null or c < 0 then perform obg.falla('Escribe el precio de venta.'); end if;
      cu := obg.sale(p_negocio, pid, q, v);
      perform obg.pon_mov(p_negocio, 'ventas', jsonb_build_object('id',mid,'fecha',f,'folio',fo,'productoId',pid,'cantidad',q,'precio',c,'costoUnit',cu,'cliente',obg.t(d,'cliente',60),'metodo',m), v);
    end loop;

  elsif p_accion = 'cobrar' then
    f := obg.fecha(d); m := obg.t(d,'metodo',20);
    if m not in ('Efectivo','Tarjeta','Transferencia') then perform obg.falla('Elige cómo te pagaron.'); end if;
    update obg.movimientos set data = data || jsonb_build_object('cobrado', f, 'cobroMetodo', m), rev = v
      where negocio = p_negocio and tipo = 'ventas' and not borrado and data->>'metodo' = 'Crédito' and coalesce(data->>'cobrado','') = ''
        and id in (select jsonb_array_elements_text(d->'ids'));
    if not found then perform obg.falla('Esa venta ya estaba cobrada.'); end if;

  elsif p_accion = 'articulo' then
    mid := obg.idmov(d); a := obg.articulo(p_negocio, mid);
    if a is null and exists (select 1 from obg.articulos where negocio = p_negocio and id = mid) then perform obg.falla('Ese artículo ya fue eliminado.'); end if;
    if obg.t(d,'nombre',80) = '' then perform obg.falla('Escribe el nombre del artículo.'); end if;
    foreach k in array array['stock','minimo','costo','precio'] loop
      if obg.n(d,k) is null or obg.n(d,k) < 0 then perform obg.falla('Los números no pueden ser negativos.'); end if;
    end loop;
    if exists (select 1 from obg.articulos where negocio = p_negocio and not borrado and id <> mid and lower(data->>'nombre') = lower(obg.t(d,'nombre',80))) then perform obg.falla('Ya existe un artículo con ese nombre.'); end if;
    if obg.t(d,'sku',24) = '' then perform obg.falla('Escribe la clave del artículo.'); end if;
    if exists (select 1 from obg.articulos where negocio = p_negocio and not borrado and id <> mid and lower(data->>'sku') = lower(obg.t(d,'sku',24))) then perform obg.falla('Ya existe un artículo con esa clave.'); end if;
    if obg.t(d,'codigo',48) <> '' and exists (select 1 from obg.articulos where negocio = p_negocio and not borrado and id <> mid and data->>'codigo' = obg.t(d,'codigo',48)) then perform obg.falla('Ese código de barras ya lo tiene otro artículo.'); end if;
    x := jsonb_build_object('id',mid,'nombre',obg.t(d,'nombre',80),'tipo',case when d->>'tipo' = 'materia' then 'materia' else 'producto' end,
      'sku',obg.t(d,'sku',24),'codigo',obg.t(d,'codigo',48),'categoria',obg.t(d,'categoria',40),'unidad',coalesce(nullif(obg.t(d,'unidad',12),''),'pza'),
      'minimo',obg.n(d,'minimo'),'precio',obg.n(d,'precio'));
    if a is null then
      perform obg.pon_articulo(p_negocio, mid, x || jsonb_build_object('stock',obg.n(d,'stock'),'costo',obg.n(d,'costo'),'receta','[]'::jsonb), v);
    else
      -- Solo se aplica la diferencia que capturó la persona, por si alguien vendió mientras editaba
      dif := obg.n(d,'stock') - coalesce(obg.n(d,'stockAntes'), obg.n(a,'stock'));
      c := case when obg.n(d,'costo') is distinct from obg.n(d,'costoAntes') then obg.n(d,'costo') else coalesce(obg.n(a,'costo'),0) end;
      q := coalesce(obg.n(a,'stock'),0) + dif;
      if q < 0 then perform obg.falla('La existencia cambió mientras editabas. Cierra y vuelve a intentarlo.'); end if;
      perform obg.pon_articulo(p_negocio, mid, a || x || jsonb_build_object('stock',q,'costo',c), v);
      if abs(dif) > 1e-9 then
        perform obg.pon_mov(p_negocio, 'ajustes', jsonb_build_object('id','j' || replace(gen_random_uuid()::text,'-',''),'fecha',obg.fecha(d),'productoId',mid,'cantidad',dif,'costoUnit',c,'nota',coalesce(nullif(obg.t(d,'nota',100),''),'Ajuste manual')), v);
      end if;
    end if;

  elsif p_accion = 'eliminar_articulo' then
    mid := d->>'id';
    update obg.articulos set borrado = true, rev = v where negocio = p_negocio and id = mid and not borrado;
    update obg.articulos set rev = v, data = data || jsonb_build_object('receta', (select coalesce(jsonb_agg(e),'[]') from jsonb_array_elements(data->'receta') e where e->>'productoId' <> mid))
      where negocio = p_negocio and not borrado and jsonb_typeof(data->'receta') = 'array' and data->'receta' @> jsonb_build_array(jsonb_build_object('productoId', mid));

  elsif p_accion = 'eliminar' then
    k := d->>'tipo'; mid := d->>'id';
    if k not in ('compras','produccion','ventas','perdidas','gastos') then perform obg.falla('Ese registro no se puede eliminar.'); end if;
    select data into x from obg.movimientos where negocio = p_negocio and tipo = k and id = mid and not borrado;
    if x is null then return public.obg_estado(p_negocio, p_desde); end if;
    pid := x->>'productoId'; q := coalesce(obg.n(x,'cantidad'),0); cu := coalesce(obg.n(x,'costoUnit'),0); a := obg.articulo(p_negocio, pid);
    if k in ('ventas','perdidas') then perform obg.entra(p_negocio, pid, q, cu, v);
    elsif k in ('compras','produccion') then
      if a is not null and coalesce(obg.n(a,'stock'),0) + 1e-9 < q then
        perform obg.falla(format('No se puede borrar: ya se usaron o vendieron unidades de %s.', a->>'nombre'));
      end if;
      perform obg.revierte(p_negocio, pid, q, cu, v);
      if k = 'produccion' then
        for i in select e from jsonb_array_elements(x->'insumos') e loop
          perform obg.entra(p_negocio, i->>'productoId', obg.n(i,'cantidad'), coalesce(obg.n(i,'costoUnit'),0), v);
        end loop;
      end if;
    end if;
    update obg.movimientos set borrado = true, rev = v where negocio = p_negocio and tipo = k and id = mid;

  elsif p_accion = 'config' then
    update obg.negocios set nombre = coalesce(nullif(obg.t(d,'negocio',60),''),'Mi negocio'), ticket = obg.t(d,'ticket',160),
      moneda = case when d->>'moneda' ~ '^[A-Z]{3}$' then d->>'moneda' else moneda end where id = p_negocio;

  elsif p_accion = 'importar' then
    if jsonb_typeof(d->'productos') is distinct from 'array' then perform obg.falla('Ese archivo no es un respaldo de OBG Audit.'); end if;
    update obg.articulos set borrado = true, rev = v where negocio = p_negocio and not borrado;
    update obg.movimientos set borrado = true, rev = v where negocio = p_negocio and not borrado;
    insert into obg.articulos(negocio, id, data, rev) select distinct on (e->>'id') p_negocio, left(e->>'id',60), e, v from jsonb_array_elements(d->'productos') e where e->>'id' is not null
      on conflict (negocio, id) do update set data = excluded.data, rev = v, borrado = false;
    foreach k in array array['compras','produccion','ventas','perdidas','gastos','ajustes'] loop
      if jsonb_typeof(d->k) is distinct from 'array' then continue; end if;
      insert into obg.movimientos(negocio, tipo, id, data, usuario, rev) select distinct on (e->>'id') p_negocio, k, left(e->>'id',60), e, auth.uid(), v from jsonb_array_elements(d->k) e where e->>'id' is not null
        on conflict (negocio, tipo, id) do update set data = excluded.data, usuario = excluded.usuario, rev = v, borrado = false;
    end loop;
    update obg.negocios set folio = greatest(folio, coalesce((select max(obg.n(data,'folio')) from obg.movimientos where negocio = p_negocio and tipo = 'ventas' and not borrado),0)::bigint) where id = p_negocio;

  else perform obg.falla('Acción desconocida.');
  end if;
  return public.obg_estado(p_negocio, p_desde);
end $$;

-- ---------- Negocios y equipo ----------
create or replace function public.obg_mis_negocios() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'nombre', g.nombre, 'rol', m.rol) order by g.nombre), '[]')
  from obg.miembros m join obg.negocios g on g.id = m.negocio where m.usuario = auth.uid() $$;

create or replace function public.obg_crear_negocio(p_nombre text, p_moneda text, p_usuario text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare g uuid;
begin
  if auth.uid() is null then perform obg.falla('Inicia sesión.'); end if;
  if (select count(*) from obg.negocios where creado_por = auth.uid()) >= 50 then perform obg.falla('Llegaste al límite de 50 negocios por cuenta.'); end if;
  insert into obg.negocios(nombre, moneda, creado_por) values (coalesce(nullif(left(btrim(p_nombre),60),''),'Mi negocio'), case when p_moneda ~ '^[A-Z]{3}$' then p_moneda else 'MXN' end, auth.uid()) returning id into g;
  insert into obg.miembros(negocio, usuario, nombre, rol) values (g, auth.uid(), left(coalesce(p_usuario,''),60), 'dueno');
  return g;
end $$;

create or replace function public.obg_equipo(p_negocio uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if obg.rol(p_negocio) <> 'dueno' then raise exception 'Solo el dueño puede ver el equipo.' using errcode = '42501'; end if;
  return (select jsonb_agg(jsonb_build_object('id', m.usuario, 'nombre', m.nombre, 'correo', u.email, 'rol', m.rol, 'yo', m.usuario = auth.uid()) order by m.desde)
    from obg.miembros m join auth.users u on u.id = m.usuario where m.negocio = p_negocio);
end $$;

create or replace function public.obg_invitar(p_negocio uuid, p_rol text) returns text language plpgsql security definer set search_path = '' as $$
declare c text;
begin
  if obg.rol(p_negocio) <> 'dueno' then raise exception 'Solo el dueño puede invitar.' using errcode = '42501'; end if;
  if p_rol is null or p_rol not in ('dueno','encargado','vendedor') then perform obg.falla('Elige el puesto.'); end if;
  delete from obg.invitaciones where vence < now();
  if (select count(*) from obg.invitaciones where negocio = p_negocio) >= 30 then perform obg.falla('Hay demasiadas invitaciones sin usar. Espera a que venzan.'); end if;
  c := upper(left(replace(gen_random_uuid()::text,'-',''),12));
  insert into obg.invitaciones(codigo, negocio, rol) values (c, p_negocio, p_rol);
  return c;
end $$;

create or replace function public.obg_unirse(p_codigo text, p_usuario text) returns uuid language plpgsql security definer set search_path = '' as $$
declare i obg.invitaciones; c text := upper(regexp_replace(coalesce(p_codigo,''),'[^A-Za-z0-9]','','g'));
begin
  if auth.uid() is null then perform obg.falla('Inicia sesión.'); end if;
  select * into i from obg.invitaciones where codigo = c and vence > now() for update;
  if i.codigo is null then perform obg.falla('Esa invitación no existe, ya se usó o venció. Pide una nueva.'); end if;
  if exists (select 1 from obg.miembros where negocio = i.negocio and usuario = auth.uid()) then return i.negocio; end if;
  insert into obg.miembros(negocio, usuario, nombre, rol) values (i.negocio, auth.uid(), left(coalesce(p_usuario,''),60), i.rol);
  delete from obg.invitaciones where codigo = c;
  return i.negocio;
end $$;

create or replace function public.obg_quitar(p_negocio uuid, p_usuario uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if obg.rol(p_negocio) <> 'dueno' and p_usuario is distinct from auth.uid() then raise exception 'Solo el dueño puede quitar personas.' using errcode = '42501'; end if;
  perform 1 from obg.negocios where id = p_negocio for update;
  if (select rol from obg.miembros where negocio = p_negocio and usuario = p_usuario) = 'dueno'
     and (select count(*) from obg.miembros where negocio = p_negocio and rol = 'dueno') = 1 then perform obg.falla('El negocio necesita al menos un dueño.'); end if;
  delete from obg.miembros where negocio = p_negocio and usuario = p_usuario;
end $$;

create or replace function public.obg_eliminar_negocio(p_negocio uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if obg.rol(p_negocio) <> 'dueno' then raise exception 'Solo el dueño puede eliminar el negocio.' using errcode = '42501'; end if;
  delete from obg.negocios where id = p_negocio;
end $$;

-- ---------- Permisos: nadie sin sesión puede llamar nada ----------
revoke all on all tables in schema obg from public, anon, authenticated;
revoke all on all functions in schema obg from public, anon, authenticated;
do $$ declare f text; begin
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and p.proname like 'obg\_%' loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

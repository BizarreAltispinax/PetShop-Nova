import React, { useEffect, useState } from 'react';
import { Edit2, KeyRound, MapPin, Plus, PowerOff, Star, Trash2, User as UserIcon } from 'lucide-react';
import { useDb } from '../../store/db';
import { useApi } from '../../hooks/useApi';
import { api, mensajeError } from '../../api/client';
import { Cliente, Direccion, MiResena } from '../../types';
import { formatCRC, formatDate, toYmd } from '../../utils/format';
import { AlertBanner, Button, ConfirmModal, Input, Modal, SafeImage, StarRating, Textarea } from '../../components/ui/DesignSystemKit';
import { AddressModal } from '../../components/AddressModal';

// Perfil del cliente: sp_Cliente_Obtener / sp_Cliente_Actualizar, cambio de contraseña
// (la API verifica la actual con bcrypt), direcciones (sp_Direccion_*) y reseñas propias
// (sp_Resena_ListarPorCliente / Actualizar / Eliminar: solo puede tocar las suyas).
export const ProfilePage: React.FC = () => {
  const { esCliente, addToast, recargarSesion, recargarCarrito } = useDb();
  const perfil = useApi<Cliente>(esCliente ? '/mi/perfil' : null);
  const direcciones = useApi<Direccion[]>(esCliente ? '/mi/direcciones' : null);
  const resenas = useApi<MiResena[]>(esCliente ? '/mi/resenas' : null);
  const [tab, setTab] = useState<'datos' | 'seguridad' | 'direcciones' | 'resenas'>('datos');

  const [nombre, setNombre] = useState('');
  const [apellidos, setApellidos] = useState('');
  const [telefono, setTelefono] = useState('');
  const [fechaNacimiento, setFechaNacimiento] = useState('');
  const [profileErr, setProfileErr] = useState<string | null>(null);
  const [guardandoPerfil, setGuardandoPerfil] = useState(false);

  const [passActual, setPassActual] = useState('');
  const [passNueva, setPassNueva] = useState('');
  const [passConfirm, setPassConfirm] = useState('');
  const [passErr, setPassErr] = useState<string | null>(null);
  const [guardandoClave, setGuardandoClave] = useState(false);

  const [addrModalOpen, setAddrModalOpen] = useState(false);
  const [editingAddr, setEditingAddr] = useState<Direccion | null>(null);
  const [deactivateTarget, setDeactivateTarget] = useState<Direccion | null>(null);

  const [editingReview, setEditingReview] = useState<MiResena | null>(null);
  const [reviewStars, setReviewStars] = useState(5);
  const [reviewText, setReviewText] = useState('');
  const [reviewErr, setReviewErr] = useState<string | null>(null);
  const [guardandoResena, setGuardandoResena] = useState(false);
  const [deleteReview, setDeleteReview] = useState<MiResena | null>(null);

  useEffect(() => {
    if (perfil.datos) {
      setNombre(perfil.datos.nombreCliente);
      setApellidos(perfil.datos.apellidos);
      setTelefono(perfil.datos.telefono ?? '');
      setFechaNacimiento(toYmd(perfil.datos.fechaNacimiento));
    }
  }, [perfil.datos]);

  if (!esCliente) return null;

  const handleSaveProfile = async (e: React.FormEvent) => {
    e.preventDefault();
    setProfileErr(null);
    setGuardandoPerfil(true);
    try {
      await api.put('/mi/perfil', { nombreCliente: nombre.trim(), apellidos: apellidos.trim(), telefono: telefono.trim() || null, fechaNacimiento });
      addToast('success', 'Perfil actualizado', 'Sus datos personales fueron guardados.');
      await Promise.all([perfil.recargar(), recargarSesion()]);
    } catch (err) {
      setProfileErr(mensajeError(err));
    } finally {
      setGuardandoPerfil(false);
    }
  };

  const handleSavePassword = async (e: React.FormEvent) => {
    e.preventDefault();
    setPassErr(null);
    if (passNueva !== passConfirm) {
      setPassErr('La confirmación de contraseña no coincide.');
      return;
    }
    setGuardandoClave(true);
    try {
      await api.put('/auth/password', { actual: passActual, nueva: passNueva });
      addToast('success', 'Contraseña actualizada', 'Su nueva contraseña ya está activa.');
      setPassActual('');
      setPassNueva('');
      setPassConfirm('');
    } catch (err) {
      setPassErr(mensajeError(err));
    } finally {
      setGuardandoClave(false);
    }
  };

  const desactivarDireccion = async (d: Direccion) => {
    try {
      await api.delete(`/mi/direcciones/${d.idDireccion}`);
      addToast('success', 'Dirección desactivada');
      await Promise.all([direcciones.recargar(), recargarCarrito()]);
    } catch (err) {
      addToast('error', 'No se pudo desactivar la dirección', mensajeError(err));
    }
  };

  const abrirEdicionResena = (r: MiResena) => {
    setEditingReview(r);
    setReviewStars(r.calificacion);
    setReviewText(r.comentario ?? '');
    setReviewErr(null);
  };

  const guardarResena = async () => {
    if (!editingReview) return;
    setReviewErr(null);
    setGuardandoResena(true);
    try {
      await api.put(`/mi/resenas/${editingReview.idResena}`, { calificacion: reviewStars, comentario: reviewText.trim() || null });
      addToast('success', 'Reseña actualizada');
      setEditingReview(null);
      await resenas.recargar();
    } catch (err) {
      setReviewErr(mensajeError(err));
    } finally {
      setGuardandoResena(false);
    }
  };

  const eliminarResena = async (r: MiResena) => {
    try {
      await api.delete(`/mi/resenas/${r.idResena}`);
      addToast('success', 'Reseña eliminada');
      await resenas.recargar();
    } catch (err) {
      addToast('error', 'No se pudo eliminar la reseña', mensajeError(err));
    }
  };

  return (
    <div className="max-w-[1000px] mx-auto px-6 py-8 space-y-6">
      <div>
        <h1 className="text-2xl sm:text-3xl font-extrabold text-slate-900">Mi perfil</h1>
        <p className="text-sm text-slate-500">Administre sus datos personales, seguridad, direcciones de entrega y reseñas</p>
      </div>

      {perfil.error && <AlertBanner variant="error">{perfil.error}</AlertBanner>}

      <div className="bg-white rounded-[12px] border border-slate-200 overflow-hidden">
        <div className="flex border-b border-slate-200 bg-slate-50 px-6 overflow-x-auto">
          {[
            { id: 'datos', label: 'Datos personales', icon: UserIcon },
            { id: 'seguridad', label: 'Seguridad', icon: KeyRound },
            { id: 'direcciones', label: 'Mis direcciones', icon: MapPin },
            { id: 'resenas', label: 'Mis reseñas', icon: Star },
          ].map((t) => {
            const Icon = t.icon;
            return (
              <button
                key={t.id}
                type="button"
                onClick={() => setTab(t.id as typeof tab)}
                className={`inline-flex items-center gap-2 px-5 py-3.5 text-sm font-semibold border-b-2 transition-colors whitespace-nowrap cursor-pointer ${
                  tab === t.id ? 'border-[#0F8B8D] text-[#0F8B8D] bg-white' : 'border-transparent text-slate-600 hover:text-slate-900'
                }`}
              >
                <Icon className="w-4 h-4" />
                {t.label}
              </button>
            );
          })}
        </div>

        <div className="p-6 lg:p-8">
          {tab === 'datos' && (
            <form onSubmit={handleSaveProfile} className="max-w-xl space-y-4">
              {profileErr && <AlertBanner variant="error">{profileErr}</AlertBanner>}
              <Input label="Correo electrónico" value={perfil.datos?.correo ?? ''} disabled hint="El correo es su identificador único y no se puede modificar." />
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <Input label="Nombre" value={nombre} onChange={(e) => setNombre(e.target.value)} maxLength={80} required />
                <Input label="Apellidos" value={apellidos} onChange={(e) => setApellidos(e.target.value)} maxLength={100} required />
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <Input label="Teléfono" value={telefono} onChange={(e) => setTelefono(e.target.value)} maxLength={20} />
                <Input label="Fecha de nacimiento" type="date" value={fechaNacimiento} onChange={(e) => setFechaNacimiento(e.target.value)} required />
              </div>
              <div className="pt-2">
                <Button type="submit" variant="primary" loading={guardandoPerfil}>
                  Guardar
                </Button>
              </div>
            </form>
          )}

          {tab === 'seguridad' && (
            <form onSubmit={handleSavePassword} className="max-w-md space-y-4">
              {passErr && <AlertBanner variant="error">{passErr}</AlertBanner>}
              <Input label="Contraseña actual" type="password" value={passActual} onChange={(e) => setPassActual(e.target.value)} autoComplete="current-password" required />
              <Input label="Nueva contraseña" type="password" value={passNueva} onChange={(e) => setPassNueva(e.target.value)} hint="Mínimo 8 caracteres." autoComplete="new-password" required />
              <Input label="Confirmar nueva contraseña" type="password" value={passConfirm} onChange={(e) => setPassConfirm(e.target.value)} autoComplete="new-password" required />
              <div className="pt-2">
                <Button type="submit" variant="primary" loading={guardandoClave}>
                  Actualizar contraseña
                </Button>
              </div>
            </form>
          )}

          {tab === 'direcciones' && (
            <div className="space-y-5">
              <div className="flex flex-wrap items-center justify-between gap-4">
                <p className="text-sm text-slate-600">
                  Si la dirección ya se usó en un pedido, se guarda como una dirección nueva para conservar el historial.
                </p>
                <Button
                  variant="primary"
                  size="sm"
                  onClick={() => {
                    setEditingAddr(null);
                    setAddrModalOpen(true);
                  }}
                >
                  <Plus className="w-4 h-4" /> Agregar dirección
                </Button>
              </div>

              {direcciones.error && <AlertBanner variant="error">{direcciones.error}</AlertBanner>}
              {!direcciones.cargando && (direcciones.datos ?? []).length === 0 && (
                <p className="text-sm text-slate-500">No tiene direcciones activas.</p>
              )}

              <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                {(direcciones.datos ?? []).map((d) => (
                  <div key={d.idDireccion} className="rounded-[12px] border border-slate-200 p-5 flex flex-col justify-between gap-4">
                    <div className="space-y-1.5">
                      <div className="flex items-center justify-between gap-2">
                        <span className="font-bold text-slate-900">{d.lineaDireccion}</span>
                        {d.esPrincipal && (
                          <span className="text-xs font-semibold px-2 py-0.5 rounded bg-teal-50 text-[#0F8B8D] border border-teal-200 shrink-0">Principal</span>
                        )}
                      </div>
                      <p className="text-xs text-slate-500">
                        {d.ciudad}, {d.provincia}
                        {d.codigoPostal ? ` · CP ${d.codigoPostal}` : ''}
                      </p>
                      <div className="text-xs font-medium text-slate-600 pt-1">
                        Zona: {d.nombreZonaEnvio} ({formatCRC(d.tarifa)})
                      </div>
                    </div>
                    <div className="flex items-center gap-2 pt-2 border-t border-slate-100">
                      <Button
                        size="sm"
                        variant="secondary"
                        onClick={() => {
                          setEditingAddr(d);
                          setAddrModalOpen(true);
                        }}
                      >
                        <Edit2 className="w-3.5 h-3.5" /> Editar
                      </Button>
                      <Button size="sm" variant="ghost" onClick={() => setDeactivateTarget(d)} className="text-red-600 hover:text-red-700 hover:bg-red-50">
                        <PowerOff className="w-3.5 h-3.5" /> Desactivar
                      </Button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}

          {tab === 'resenas' && (
            <div className="space-y-5">
              <p className="text-sm text-slate-600">
                Puede reseñar los productos que ya recibió desde la página de cada producto. Aquí puede corregir o eliminar sus reseñas.
              </p>

              {resenas.error && <AlertBanner variant="error">{resenas.error}</AlertBanner>}
              {!resenas.cargando && (resenas.datos ?? []).length === 0 && (
                <p className="text-sm text-slate-500">Todavía no ha escrito reseñas.</p>
              )}

              <div className="divide-y divide-slate-100">
                {(resenas.datos ?? []).map((r) => (
                  <div key={r.idResena} className="py-4 flex flex-col sm:flex-row sm:items-start gap-4">
                    <SafeImage src={r.urlImagen ?? undefined} alt={r.nombreProducto} className="w-16 h-16 rounded-[8px] object-cover border border-slate-200 shrink-0" />
                    <div className="flex-1 min-w-0 space-y-1">
                      <div className="font-bold text-slate-900">{r.nombreProducto}</div>
                      <div className="flex items-center gap-2 text-xs text-slate-500">
                        <StarRating value={r.calificacion} />
                        <span>
                          {r.sku} · {formatDate(r.fecha)}
                        </span>
                      </div>
                      {r.comentario && <p className="text-sm text-slate-700">{r.comentario}</p>}
                    </div>
                    <div className="flex items-center gap-2 shrink-0">
                      <Button size="sm" variant="secondary" onClick={() => abrirEdicionResena(r)}>
                        <Edit2 className="w-3.5 h-3.5" /> Editar
                      </Button>
                      <Button size="sm" variant="ghost" onClick={() => setDeleteReview(r)} className="text-red-600 hover:text-red-700 hover:bg-red-50">
                        <Trash2 className="w-3.5 h-3.5" /> Eliminar
                      </Button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>
      </div>

      <Modal
        open={Boolean(editingReview)}
        onClose={() => setEditingReview(null)}
        title={`Editar reseña · ${editingReview?.nombreProducto ?? ''}`}
        footer={
          <>
            <Button variant="secondary" onClick={() => setEditingReview(null)}>
              Cancelar
            </Button>
            <Button variant="primary" loading={guardandoResena} onClick={() => void guardarResena()}>
              Guardar
            </Button>
          </>
        }
      >
        <div className="space-y-4">
          {reviewErr && <AlertBanner variant="error">{reviewErr}</AlertBanner>}
          <div className="space-y-1.5">
            <span className="text-sm font-semibold text-slate-700">Calificación</span>
            <div>
              <StarRating value={reviewStars} onChange={setReviewStars} readOnly={false} size="lg" />
            </div>
          </div>
          <Textarea label="Comentario" value={reviewText} onChange={(e) => setReviewText(e.target.value)} maxLength={500} rows={4} />
        </div>
      </Modal>

      <ConfirmModal
        open={Boolean(deleteReview)}
        onClose={() => setDeleteReview(null)}
        onConfirm={() => {
          if (deleteReview) void eliminarResena(deleteReview);
          setDeleteReview(null);
        }}
        title="Eliminar reseña"
        message={`¿Seguro que desea eliminar su reseña de "${deleteReview?.nombreProducto ?? ''}"?`}
        confirmLabel="Eliminar"
        variant="danger"
      />

      <AddressModal
        open={addrModalOpen}
        onClose={() => setAddrModalOpen(false)}
        editingAddress={editingAddr}
        onSaved={() => {
          void direcciones.recargar();
          void recargarCarrito();
        }}
      />

      <ConfirmModal
        open={Boolean(deactivateTarget)}
        onClose={() => setDeactivateTarget(null)}
        onConfirm={() => {
          if (deactivateTarget) void desactivarDireccion(deactivateTarget);
          setDeactivateTarget(null);
        }}
        title="Desactivar dirección"
        message={`¿Seguro que desea desactivar la dirección "${deactivateTarget?.lineaDireccion ?? ''}"?`}
        confirmLabel="Desactivar"
        variant="danger"
      />
    </div>
  );
};

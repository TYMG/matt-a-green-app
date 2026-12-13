import type { Colors, ErrorCorrection } from '../api';
import { destinationProblem } from '../validation';

export interface FieldValues {
  destination: string;
  label: string;
  notes: string;
  placement: string;
  colors: Colors;
  error_correction: ErrorCorrection;
  uppercase: boolean;
}

export const DEFAULT_FIELDS: FieldValues = {
  destination: 'https://',
  label: '',
  notes: '',
  placement: '',
  colors: { dark: '#000000', light: '#ffffff' },
  error_correction: 'M',
  uppercase: false,
};

const OPTIONAL: { key: 'finder_dark' | 'finder_light' | 'data_dark'; label: string }[] = [
  { key: 'finder_dark', label: 'Corner eyes' },
  { key: 'finder_light', label: 'Corner eyes, light part' },
  { key: 'data_dark', label: 'Data squares' },
];

export default function CodeFields({ value, onChange }: { value: FieldValues; onChange: (v: FieldValues) => void }) {
  const set = <K extends keyof FieldValues>(k: K, v: FieldValues[K]) => onChange({ ...value, [k]: v });
  const setColor = (k: keyof Colors, v: string | undefined) => {
    const colors = { ...value.colors };
    if (v === undefined) delete colors[k];
    else colors[k] = v;
    set('colors', colors);
  };
  const destProblem = value.destination && value.destination !== 'https://' ? destinationProblem(value.destination) : null;

  return (
    <>
      <label>Destination
        <input type="url" value={value.destination} onChange={(e) => set('destination', e.target.value)} required maxLength={2048} />
        {destProblem && <small className="error">{destProblem}</small>}
      </label>
      <label>Label<input value={value.label} onChange={(e) => set('label', e.target.value)} maxLength={500} placeholder="Business card" /></label>
      <label>Placement<input value={value.placement} onChange={(e) => set('placement', e.target.value)} maxLength={500} placeholder="Lyman's, front window" /></label>
      <label>Notes<textarea value={value.notes} onChange={(e) => set('notes', e.target.value)} maxLength={500} rows={2} /></label>

      <fieldset>
        <legend>Colors</legend>
        <div className="colors">
          <label>Dark (code)<input type="color" value={value.colors.dark} onChange={(e) => setColor('dark', e.target.value)} /></label>
          <label>Background<input type="color" value={value.colors.light} onChange={(e) => setColor('light', e.target.value)} /></label>
          {OPTIONAL.map(({ key, label }) => (
            <label key={key}>
              <span>
                <input type="checkbox" checked={!!value.colors[key]}
                  onChange={(e) => setColor(key, e.target.checked ? (key === 'finder_light' ? value.colors.light : value.colors.dark) : undefined)} />{' '}
                {label}
              </span>
              <input type="color" disabled={!value.colors[key]} value={value.colors[key] || value.colors.dark} onChange={(e) => setColor(key, e.target.value)} />
            </label>
          ))}
        </div>
        <small>Dark on light scans best. Changing colors never changes where the code goes.</small>
      </fieldset>

      <fieldset>
        <legend>Pattern</legend>
        <label>Error correction
          <select value={value.error_correction} onChange={(e) => set('error_correction', e.target.value as ErrorCorrection)}>
            <option value="L">L (7%) smallest</option>
            <option value="M">M (15%) plain codes</option>
            <option value="Q">Q (25%)</option>
            <option value="H">H (30%) logo in the middle</option>
          </select>
        </label>
        <label className="inline">
          <input type="checkbox" checked={value.uppercase} onChange={(e) => set('uppercase', e.target.checked)} />
          Encode in capitals (HTTPS://QR.MATTAGREEN.COM/SLUG): fewer dots, smaller code. Same link.
        </label>
      </fieldset>
    </>
  );
}

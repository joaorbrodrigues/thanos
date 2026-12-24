import { createElement } from 'lwc';
import PurgeFieldPicker from 'c/purgeFieldPicker';

const OPTIONS = [
    { label: 'End Time (EndTime__c)', value: 'EndTime__c' },
    { label: 'Logging Level (LoggingLevel__c)', value: 'LoggingLevel__c' },
    { label: 'Situação (Status__c)', value: 'Status__c' }
];
const OBJECTS = [
    { label: 'Histórico de Acesso', value: 'HistoricoAcesso__c' },
    { label: 'Registro', value: 'LogEntry__c' }
];

describe('c-purge-field-picker', () => {
    let element;
    let input;
    let changes;

    const labels = () => [...element.shadowRoot.querySelectorAll('[role="option"]')].map((o) => o.textContent.trim());
    const type = async (text) => {
        input.value = text;
        input.dispatchEvent(new CustomEvent('input'));
        await Promise.resolve();
    };
    const press = async (key) => {
        input.dispatchEvent(new KeyboardEvent('keydown', { key, cancelable: true }));
        await Promise.resolve();
    };

    beforeEach(async () => {
        Element.prototype.scrollIntoView = jest.fn();
        element = createElement('c-purge-field-picker', { is: PurgeFieldPicker });
        Object.assign(element, { name: 'field', label: 'Campo', options: OPTIONS });
        changes = [];
        element.addEventListener('change', (event) => {
            changes.push(event.detail.value);
            element.value = event.detail.value;
        });
        document.body.appendChild(element);
        input = element.shadowRoot.querySelector('input');
        input.dispatchEvent(new CustomEvent('focus'));
        await Promise.resolve();
    });

    afterEach(() => {
        element.remove();
    });

    it('mostra todos os campos ao abrir', () => {
        expect(labels()).toEqual(OPTIONS.map((option) => option.label));
    });

    it('busca por rótulo ou nome de API, sem diferenciar acentos e maiúsculas', async () => {
        await type('situacao');
        expect(labels()).toEqual(['Situação (Status__c)']);
        await type('LEVEL log');
        expect(labels()).toEqual(['Logging Level (LoggingLevel__c)']);
        await type('endtime__c');
        expect(labels()).toEqual(['End Time (EndTime__c)']);
        await type('xyz');
        expect(labels()).toEqual([]);
        expect(element.shadowRoot.querySelector('[role="status"]')).not.toBeNull();
    });

    it('seleciona com clique e mostra tudo ao reabrir', async () => {
        await type('level');
        element.shadowRoot.querySelector('[role="option"]').click();
        await Promise.resolve();
        await Promise.resolve();
        expect(changes).toEqual(['LoggingLevel__c']);
        expect(input.value).toBe('Logging Level (LoggingLevel__c)');
        expect(labels()).toEqual([]);

        input.click();
        await Promise.resolve();
        expect(labels()).toHaveLength(3);
    });

    it('seleciona com o teclado', async () => {
        await press('ArrowDown');
        await press('ArrowDown');
        await press('Enter');
        expect(changes).toEqual(['LoggingLevel__c']);
    });

    it('descarta o texto que não virou seleção', async () => {
        element.value = 'EndTime__c';
        await type('level');
        input.dispatchEvent(new CustomEvent('blur'));
        await Promise.resolve();
        expect(input.value).toBe('End Time (EndTime__c)');

        await type('level');
        await press('Escape');
        expect(input.value).toBe('End Time (EndTime__c)');
        expect(changes).toEqual([]);
    });

    it('busca pelo nome de API mesmo quando o rótulo não o mostra', async () => {
        element.options = OBJECTS;
        await type('logentry');
        expect(labels()).toEqual(['Registro']);
    });

    it('exige uma seleção', async () => {
        expect(element.reportValidity()).toBe(false);
        await Promise.resolve();
        expect(element.shadowRoot.querySelector('.slds-has-error')).not.toBeNull();
        element.value = 'EndTime__c';
        await Promise.resolve();
        expect(element.shadowRoot.querySelector('.slds-has-error')).toBeNull();
        expect(element.reportValidity()).toBe(true);
    });

    it('não repassa o evento change nativo do campo de texto', () => {
        input.dispatchEvent(new CustomEvent('change', { bubbles: true, composed: true }));
        expect(changes).toEqual([]);
    });
});
